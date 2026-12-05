import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "tools" / "prune-old-images.py"
PROD, TEST, STOPPED, ROLLBACK, OLD, CONFIG = (
    f"sha256:{digit * 64}" for digit in "123456"
)
PROJECT = "com.docker.compose.project"
SERVICE = "com.docker.compose.service"
DIGEST = f"registry.example/site@sha256:{'f' * 64}"


def container(name, image, *, project="prod", service="backend", status="running", code=0):
    return {
        "Id": name,
        "Name": f"/{name}",
        "Image": image,
        "Config": {"Labels": {PROJECT: project, SERVICE: service}},
        "State": {"Status": status, "ExitCode": code},
    }


class TestPruneOldImages(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("prune_old_images", SCRIPT)
        cls.tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.tool)

    def setUp(self):
        self.images = [
            {"Id": image_id, "RepoTags": None, "RepoDigests": None}
            for image_id in (PROD, TEST, STOPPED, ROLLBACK, OLD, CONFIG)
        ]
        self.images[3].update(RepoTags=["registry.example/site:previous"], RepoDigests=[DIGEST])
        self.containers = [
            container("prod-backend", PROD),
            container("test-backend", TEST, project="test"),
            container("test-stopped", STOPPED, project="test", status="exited"),
            container("prod-configurator-1", CONFIG, service="configurator", status="exited"),
        ]

    def run_tool(self, *args, fail_container_rm=False):
        running = [obj["Id"] for obj in self.containers if obj["State"]["Status"] == "running"]

        def docker(command, **kwargs):
            if command[:2] == ["df", "-h"]:
                output = "Filesystem Available\n/dev/mock 10G\n"
            elif command[1:3] == ["ps", "-q"]:
                output = "\n".join(running)
            elif command[1:3] == ["ps", "-aq"]:
                output = "\n".join(obj["Id"] for obj in self.containers)
            elif command[1:3] == ["container", "inspect"]:
                output = json.dumps([obj for obj in self.containers if obj["Id"] in command[3:]])
            elif command[1:3] == ["image", "ls"]:
                output = "\n".join(obj["Id"] for obj in self.images)
            elif command[1:3] == ["image", "inspect"]:
                output = json.dumps(self.images)
            elif command[1:3] == ["container", "rm"]:
                if fail_container_rm:
                    return subprocess.CompletedProcess(command, 1, "", "container is in use")
                self.containers = [obj for obj in self.containers if obj["Id"] != command[-1]]
                output = command[-1]
            elif command[1:3] in (["image", "rm"], ["builder", "prune"]):
                output = "reclaimed"
            else:
                self.fail(f"Unexpected command {command}")
            return subprocess.CompletedProcess(command, 0, output, "")

        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            patch.object(subprocess, "run", side_effect=docker) as run,
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            status = self.tool.main(args)
        mutations = [
            call.args[0][1:] for call in run.call_args_list
            if call.args[0][2] in ("rm", "prune")
        ]
        return status, stdout.getvalue(), stderr.getvalue(), mutations

    def test_dry_run_preserves_running_sites_stopped_containers_and_rollback(self):
        for ref in (ROLLBACK, ROLLBACK[7:19], "registry.example/site:previous", DIGEST):
            with self.subTest(ref=ref):
                status, stdout, _, mutations = self.run_tool("--keep-image", ref, "--prune-builder")
                self.assertEqual(status, 0)
                self.assertEqual(mutations, [])
                self.assertIn(f"KEEP {PROD}", stdout)
                self.assertIn(f"KEEP {TEST}", stdout)
                self.assertIn(f"KEEP {STOPPED}", stdout)
                self.assertIn(f"KEEP {ROLLBACK}", stdout)
                self.assertIn(f"KEEP {CONFIG}", stdout)
                self.assertIn(f"REMOVE {OLD}", stdout)

    def test_missing_rollback_blocks_all_mutations_by_default(self):
        status, _, stderr, mutations = self.run_tool(
            "--apply", "--keep-image", "missing:previous",
            "--remove-exited-configurator", "prod", "--prune-builder",
        )
        self.assertEqual(status, 1)
        self.assertIn("missing:previous", stderr)
        self.assertEqual(mutations, [])

    def test_allow_missing_rollback_and_read_repeated_keep_files(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "first.txt"
            second = Path(directory) / "second.txt"
            first.write_text(f"\n # previous version\n {DIGEST}\n", encoding="utf-8")
            second.write_text("missing:previous\n", encoding="utf-8")
            status, stdout, stderr, mutations = self.run_tool(
                "--apply", "--allow-missing-keep", "--keep-from-file", str(first),
                "--keep-from-file", str(second), "--prune-builder",
            )
        self.assertEqual(status, 0)
        self.assertIn(f"KEEP {ROLLBACK}", stdout)
        self.assertIn("missing:previous", stderr)
        self.assertEqual(mutations, [["image", "rm", "--no-prune", OLD], ["builder", "prune", "-f"]])

    def test_only_successful_exited_configurator_in_target_project_is_removed(self):
        self.containers.extend([
            container("test-configurator-1", TEST, project="test", service="configurator", status="exited"),
            container("prod-configurator-failed", PROD, service="configurator", status="exited", code=1),
            container("prod-configurator-running", PROD, service="configurator"),
            container("prod-configurator-created", PROD, service="configurator", status="created"),
            container("my-configurator-worker", STOPPED, status="exited"),
        ])
        args = ("--remove-exited-configurator", "prod", "--keep-image", ROLLBACK)
        status, stdout, _, mutations = self.run_tool("--dry-run", *args)
        self.assertEqual(status, 0)
        self.assertIn("REMOVE CONTAINER prod-configurator-1", stdout)
        self.assertEqual(mutations, [])
        status, stdout, _, mutations = self.run_tool("--apply", *args)
        self.assertEqual(status, 0)
        self.assertIn("REMOVED CONTAINER prod-configurator-1", stdout)
        self.assertEqual(mutations, [
            ["container", "rm", "prod-configurator-1"],
            ["image", "rm", "--no-prune", OLD],
            ["image", "rm", "--no-prune", CONFIG],
        ])

    def test_failed_configurator_removal_preserves_its_image(self):
        status, _, stderr, mutations = self.run_tool(
            "--apply", "--remove-exited-configurator", "prod", "--keep-image", ROLLBACK,
            fail_container_rm=True,
        )
        self.assertEqual(status, 1)
        self.assertIn("KEEP CONTAINER prod-configurator-1", stderr)
        self.assertEqual(mutations, [
            ["container", "rm", "prod-configurator-1"],
            ["image", "rm", "--no-prune", OLD],
        ])
