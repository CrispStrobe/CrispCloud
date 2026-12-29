"""Independent scheduled check for silent scheduling and platform failures."""
import datetime as dt
import os

from nightly_release import gh_api, latest_packages, pending, validate_sha


def problems(artifacts, packages, sha, now):
    cutoff = now - dt.timedelta(hours=30)
    active = any(
        item["name"] == "platform-check-heartbeat"
        and not item["expired"]
        and item["workflow_run"]["head_branch"] == "main"
        and item["workflow_run"]["head_repository_id"] == item["workflow_run"]["repository_id"]
        and dt.datetime.fromisoformat(item["created_at"].replace("Z", "+00:00")) >= cutoff
        for item in artifacts
    )
    issues = [] if active else ["No nightly decision from main in 30 hours"]
    for platform in sorted(pending(sha, packages)):
        issues.append(f"{platform} missing for {sha}. Last available: {packages.get(platform, 'none')}")
    return issues


def main():
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = validate_sha(os.environ["GITHUB_SHA"])
    heartbeats = gh_api(f"repos/{repo}/actions/artifacts?name=platform-check-heartbeat&per_page=100")
    issues = problems(heartbeats["artifacts"], latest_packages(repo), sha, dt.datetime.now(dt.timezone.utc))
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        print(f"### Nightly health for {sha}", file=out)
        for issue in issues:
            print(f"- {issue}", file=out)
            print(f"::error::{issue}")
        if not issues:
            print("Scheduler and all six packages are current.", file=out)
    return int(bool(issues))


if __name__ == "__main__":
    raise SystemExit(main())
