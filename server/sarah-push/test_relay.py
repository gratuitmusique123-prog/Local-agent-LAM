import json
import time
import unittest
from relay import parse_feed, payload_for_alert, payload_for_watch, payload_for_test, parse_siren_event
from datetime import datetime, timezone

class FeedTests(unittest.TestCase):
    def setUp(self):
        self.now = time.time()
        self.row = {"id":"fixture-only", "cat":"1", "title":"תרגול", "desc":"fixture", "data":["Example locality"]}
    def test_formats(self):
        first = parse_feed(json.dumps(self.row).encode(), self.now)
        second = parse_feed(json.dumps([self.row]).encode(), self.now)
        self.assertEqual(first, second)
        self.assertEqual(len(first), 1)
        self.assertEqual(parse_feed(b"[]", self.now), [])
    def test_single_city_and_category(self):
        row = dict(self.row, data="Example locality", category=1)
        del row["cat"]
        self.assertEqual(len(parse_feed(json.dumps([row]).encode(), self.now)), 1)
    def test_invalid_is_not_clear(self):
        for body in (b"<html>blocked</html>", b"{}", b"null", b"[1]"):
            with self.assertRaises((ValueError, TypeError)):
                parse_feed(body, self.now)
    def test_test_and_stale(self):
        self.assertEqual(parse_feed(json.dumps(dict(self.row, title="בדיקה")).encode(), self.now), [])
        with self.assertRaises(ValueError):
            parse_feed(json.dumps(dict(self.row, alertStartTime=self.now-3600)).encode(), self.now)
    def test_payloads_do_not_impersonate(self):
        alert = parse_feed(json.dumps(self.row).encode(), self.now)[0]
        self.assertIn("Yoan", payload_for_alert(alert)["aps"]["alert"]["title"])
        self.assertNotEqual(payload_for_alert(alert)["aps"]["interruption-level"], "critical")
        self.assertTrue(payload_for_watch(self.now)["watchTranslation"])
    def test_siren_and_isolated_test(self):
        row = {"type":"missiles","id":"fixture-siren","cities":["Example locality"],
               "title":"fixture","instructions":"fixture only","receivedAt":datetime.fromtimestamp(self.now, timezone.utc).isoformat()}
        alert = parse_siren_event(row, self.now)
        self.assertIsNotNone(alert)
        self.assertEqual(payload_for_alert(alert)["areas"], ["Example locality"])
        self.assertIsNone(parse_siren_event(dict(row, isTest=True), self.now))
        self.assertIsNone(parse_siren_event(dict(row, type="missilesDrill"), self.now))
        self.assertIsNone(parse_siren_event(row, self.now+200))
        clear = parse_siren_event(dict(row, type="endAlert"), self.now)
        self.assertEqual(clear["type"], "endAlert")
        payload = payload_for_test(self.now, "test-fixture")
        self.assertTrue(payload["yoanSimulation"])
        self.assertNotIn("sarahIsraelInfo", payload)
        self.assertEqual(payload["aps"]["interruption-level"], "active")

if __name__ == "__main__":
    unittest.main()
