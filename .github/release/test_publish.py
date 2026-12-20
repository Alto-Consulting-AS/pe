import os
import unittest
from unittest.mock import patch

import publish as pe


class Releases(unittest.TestCase):
    def test_version(self):
        self.assertEqual(pe.build_version("2026-12-20T16:51:28Z", "5"), "2026.12.5")
        self.assertEqual(pe.build_version("2027-01-01T00:00:00Z", "1234"), "2027.01.1234")

    def test_retention(self):
        commits = [f"{n:040x}" for n in range(106)]
        builds = [dict(tag_name="build-" + sha, prerelease=True, draft=False,
                       body=pe.MARK, id=i) for i, sha in enumerate(commits)]
        builds[100]["prerelease"] = False
        builds[101]["draft"] = True
        builds[102]["body"] = "Manual prerelease"
        releases = {r["tag_name"]: r for r in reversed(builds)}
        for tag in ["v1.2.3", pe.EDGE, "build-other"]:
            releases[tag] = dict(builds[0], tag_name=tag)
        self.assertEqual(pe.history(releases.values(), commits)[pe.KEEP:], builds[103:])

        def api(route):
            tag = route.split("/")[-1]
            if route.startswith("git/"):
                return {"object": {"sha": commits[0] if tag == builds[104]["tag_name"] else tag[6:]}}
            return dict(releases[tag], prerelease=tag != builds[103]["tag_name"])

        with patch.dict(os.environ, GITHUB_REF="refs/heads/main"), \
                patch.object(pe, "releases", return_value=releases), \
                patch.object(pe, "api", side_effect=api), patch.object(pe, "mirror") as mirror, \
                patch.object(pe, "PLAN") as plan, patch.object(pe, "run") as run:
            plan.read_text.return_value = ""
            run.return_value = "\n".join(commits)
            pe.publish()
            mirror.assert_called_once_with(builds[0], releases[pe.EDGE])
            self.assertEqual(run.call_count, 2)
            run.assert_called_with("gh", "release", "delete", builds[105]["tag_name"],
                                   "--cleanup-tag", "--yes")


if __name__ == "__main__":
    unittest.main()
