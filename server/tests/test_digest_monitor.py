import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import mock

from digest import monitor
from digest.reading import SourceFailure, SourceResult
from digest.store import Store
from tests.fakes import post


class MonitorRetryTests(unittest.TestCase):
    def test_x_source_warms_and_recovers_on_second_attempt(self):
        with TemporaryDirectory() as folder:
            store = Store(Path(folder))
            source = {"id": "x/karpathy", "network": "x", "name": "Andrej"}
            calls = 0

            def fake_collect(*args, **kwargs):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise SourceFailure("refused headless")
                return SourceResult(posts=[post("x/1")], name="Andrej")

            with (
                mock.patch.object(monitor, "_collect", side_effect=fake_collect),
                mock.patch.object(monitor, "_warm_x", return_value=True) as warm,
            ):
                status, retryable = monitor._run(source, [], store, verbose=False)

            self.assertEqual(calls, 2)
            warm.assert_called_once()
            self.assertEqual(status, {"status": "ok", "name": "Andrej"})
            self.assertFalse(retryable)
            self.assertEqual([item.id for item in store.posts()], ["x/1"])

    def test_x_source_stops_after_two_source_failures(self):
        with TemporaryDirectory() as folder:
            store = Store(Path(folder))
            source = {"id": "x/karpathy", "network": "x", "name": "Andrej"}
            calls = 0

            def fake_collect(*args, **kwargs):
                nonlocal calls
                calls += 1
                raise SourceFailure(f"blocked #{calls}")

            with (
                mock.patch.object(monitor, "_collect", side_effect=fake_collect),
                mock.patch.object(monitor, "_warm_x", return_value=True),
            ):
                status, retryable = monitor._run(source, [], store, verbose=False)

            self.assertEqual(calls, 2)
            self.assertEqual(status, {"status": "failed", "detail": "blocked #2"})
            self.assertFalse(retryable)

    def test_non_x_source_does_not_warm_on_source_failure(self):
        with TemporaryDirectory() as folder:
            store = Store(Path(folder))
            source = {"id": "telegram/durov", "network": "telegram", "name": "Durov"}

            with (
                mock.patch.object(monitor, "_collect", side_effect=SourceFailure("channel private")),
                mock.patch.object(monitor, "_warm_x") as warm,
            ):
                status, retryable = monitor._run(source, [], store, verbose=False)

            warm.assert_not_called()
            self.assertEqual(status, {"status": "failed", "detail": "channel private"})
            self.assertFalse(retryable)

    def test_transient_error_stays_retryable_after_x_warmup_retry(self):
        with TemporaryDirectory() as folder:
            store = Store(Path(folder))
            source = {"id": "x/karpathy", "network": "x", "name": "Andrej"}
            calls = 0

            def fake_collect(*args, **kwargs):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise SourceFailure("refused headless")
                raise OSError("connection reset")

            with (
                mock.patch.object(monitor, "_collect", side_effect=fake_collect),
                mock.patch.object(monitor, "_warm_x", return_value=True),
            ):
                status, retryable = monitor._run(source, [], store, verbose=False)

            self.assertEqual(calls, 2)
            self.assertEqual(status, {"status": "failed", "detail": "connection reset"})
            self.assertTrue(retryable)

    def test_main_retries_transient_failure_on_second_pass(self):
        with TemporaryDirectory() as folder:
            store = Store(Path(folder))
            source = {"id": "telegram/durov", "network": "telegram", "name": "Durov", "folders": []}
            attempts = 0

            def fake_run(src, folders, st, verbose):
                nonlocal attempts
                attempts += 1
                if attempts == 1:
                    return {"status": "failed", "detail": "timeout"}, True
                return {"status": "ok", "name": "Durov"}, False

            with (
                mock.patch.object(monitor.digest_settings, "load", return_value={"enabled": True}),
                mock.patch.object(monitor.subscriptions, "load", return_value={"folders": [], "sources": [source]}),
                mock.patch.object(monitor, "Store", return_value=store),
                mock.patch.object(monitor, "_run", side_effect=fake_run),
            ):
                code = monitor.main([])

            self.assertEqual(code, 0)
            self.assertEqual(attempts, 2)
            statuses = store.source_statuses()
            self.assertEqual(len(statuses), 1)
            self.assertEqual(statuses[0]["status"], "ok")


if __name__ == "__main__":
    unittest.main()
