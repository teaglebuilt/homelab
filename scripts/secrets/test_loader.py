import unittest
from unittest.mock import patch
import json
import os
import loader


def item(name):
    values = [k + "=" + ("192.0.2.1" if k.endswith(("_IP", "_GATEWAY")) else "fake=value")
              for k in loader.CONTRACT[name]]
    return json.dumps(dict(name=name, type=2, notes="\n".join(values)))


class TestLoader(unittest.TestCase):
    def test_literal(self):
        self.assertEqual(loader.parse("homelab-secrets", "UNIFI_API_KEY=$(id)=x"),
                         {"UNIFI_API_KEY": "$(id)=x"})

    def test_invalid(self):
        for line in ("PATH=x", "EMAIL=x\nEMAIL=y", "EMAIL=", "GRAYLOG_IP=bad", "UNIFI_API_KEY=x"):
            with self.assertRaises(SystemExit):
                loader.parse("homelab-values", line)

    @patch.dict(os.environ, {"BW_CLIENTSECRET": "private", "PROXMOX_VE_API_TOKEN": "stale",
                             "N8N_API_KEY": "stale"}, clear=True)
    @patch("loader.subprocess.run")
    @patch("loader.bw")
    def test_scoped(self, bw, run):
        bw.side_effect = ["session", "", *(item(n) for n in loader.CONTRACT), ""]
        run.return_value.returncode = 7
        self.assertEqual(loader.main(["run", "kubernetes:provision-application"]), 7)
        self.assertEqual(bw.call_args.args[1], "lock")
        self.assertEqual(set(run.call_args.kwargs["env"]),
                         loader.SCOPES["kubernetes:provision-application"])

    @patch("loader.bw")
    def test_missing(self, bw):
        bw.side_effect = ["", item("homelab-secrets"), '{"type":2,"name":"homelab-values"}']
        with self.assertRaises(SystemExit):
            loader.read_notes({"BW_SESSION": "existing"}, loader.BOTH)
        self.assertEqual(bw.call_count, 3)

    @patch("loader.bw")
    def test_lock_on_error(self, bw):
        bw.side_effect = ["session", "", '{"type":1}', ""]
        with self.assertRaises(SystemExit):
            loader.read_notes({}, loader.BOTH)
        self.assertEqual(bw.call_args.args[1], "lock")

    def test_reject_command(self):
        with self.assertRaises(SystemExit):
            loader.main(["run", "env"])
