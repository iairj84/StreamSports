"""Cut a beta release in one run: bump, build, audit, publish, mirror.

Usage (from the beta branch): python3 tools/cut_release.py --notes-file NOTES.txt

Steps, stopping at the first failure:
  1. Bump the patch version and build number in pubspec.yaml.
  2. Add the notes as a new CHANGELOG.md section.
  3. flutter build apk --release --target-platform android-arm,android-arm64,
     with --build-name/--build-number pinned to the version just bumped.
  4. Audit the APK with tools/audit_apk.py; findings need --accept-audit-findings.
     Also read the version the APK's manifest actually carries and refuse to
     publish it when that disagrees with the release: a build made before the
     bump would ship the previous build under the new number, and the in-app
     updater would then offer the same version forever.
  5. Commit the two edited files, push the commit to the beta branch, create and
     push the annotated tag.
  6. Publish a prerelease holding the versioned APK.
  7. Refresh ONLY the rolling beta-latest release (tools/publish_beta_mirror.py).
     Stable moves exclusively via tools/promote_stable.py, which copies the
     exact tested bytes to stable-latest without rebuilding.

Options: --dry-run prints the plan and writes nothing; --skip-build reuses the
APK already under build/; --local stops after the commit and tag; --version and
--build override the bump; --accept-audit-findings records findings you have
reviewed.

Refuses to start while tracked source changes are uncommitted, because those
would be left out of the release commit. The generated desktop registrant files
a build rewrites are restored rather than committed, and a run that stops before
its release commit puts its version bump back, so a retry starts from the same
version instead of refusing a dirty tree. Needs the same GitHub token
as the mirror tool: GITHUB_TOKEN in the ignored `.env` or the Git credential
helper.
"""
import argparse
import datetime
import hashlib
import os
import re
from pathlib import Path
import shutil
import subprocess
import urllib.parse
import zipfile

from audit_apk import inspect_apk
from audit_repository import private_values
from publish_beta_mirror import (API, call, failure, github_token,
                                 latest_download_url, parse_pubspec_version, publish,
                                 repository_slug)

BUILD_COMMAND = ('flutter build apk --release --target-platform android-arm,android-arm64'
                 ' --build-name={version} --build-number={build}')
APK = Path('build/app/outputs/flutter-apk/app-release.apk')
PACKAGE_LINE = re.compile(r"versionCode='(\d+)'.*?versionName='([^']*)'")

# A build rewrites these with platform line endings; restore them before committing.
GENERATED = {
    'linux/flutter/generated_plugin_registrant.cc',
    'linux/flutter/generated_plugin_registrant.h',
    'linux/flutter/generated_plugins.cmake',
    'macos/Flutter/GeneratedPluginRegistrant.swift',
}


def read_text(path):
    """Read text without letting Python rewrite the file's line endings."""
    with Path(path).open('r', encoding='utf-8', newline='') as handle:
        return handle.read()


def write_text(path, text):
    with Path(path).open('w', encoding='utf-8', newline='') as handle:
        handle.write(text)


def newline_of(text):
    return '\r\n' if '\r\n' in text else '\n'


def next_release_version(version, build):
    """Patch bump plus one build number: `0.2.18`, 2511 -> `0.2.19`, 2512."""
    parts = version.split('.')
    if len(parts) != 3 or not all(part.isdigit() for part in parts):
        raise ValueError(f'Cannot bump the version {version!r}; pass --version and --build.')
    return f'{parts[0]}.{parts[1]}.{int(parts[2]) + 1}', build + 1


def bump_pubspec(text, version, build):
    """Rewrite the version line, keeping the file's own line ending."""
    pattern = re.compile(r'^(version:[ \t]*)[0-9][^\r\n]*(\r?)$', re.MULTILINE)
    updated, count = pattern.subn(
        lambda match: f'{match.group(1)}{version}+{build}{match.group(2)}', text, count=1)
    if count != 1:
        raise ValueError('pubspec.yaml has no version line to bump.')
    return updated


def tag_name(version, build):
    return f'v{version}-{build}'


def asset_name(version, build):
    return f'StreamSports-{version}-{build}-beta.apk'


def release_title(version):
    return f'StreamSports {version} beta'


def version_label(version, build):
    return f'{version} ({build})'


def branch_from_remote_head(text):
    """`ref: refs/heads/main	HEAD` -> `main`; anything unusable -> `main`."""
    match = re.search(r'ref:\s*refs/heads/(\S+)', text)
    return match.group(1) if match else 'main'


def release_branch(root):
    """The branch the release commit belongs on: always beta.

    Daily work and every cut land on beta; main moves only on promotion
    (fast-forward beta into main after tools/promote_stable.py copies the
    exact tested bytes to stable-latest). Pushing elsewhere would leave the
    version bump off beta while the release tag pointed at a commit testers
    cannot find there.
    """
    return 'beta'


def current_branch(root):
    result = git(root, 'branch', '--show-current', check=False)
    return result.stdout.strip()


def note_bullets(text):
    """One changelog bullet per non-empty line; a leading dash is optional."""
    bullets = []
    for raw in (text or '').splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith(('- ', '* ')):
            line = line[2:].strip()
        if line:
            bullets.append(line)
    if not bullets:
        raise ValueError('Release notes are empty. Pass --notes or --notes-file.')
    return bullets


def changelog_entry(version, date, notes):
    """`## 0.2.19 — 8 November 2026` followed by the bullets, as the file writes them."""
    newline = '\n'
    heading = f'## {version} — {date}'
    body = [f'- {note}' for note in notes]
    return newline.join([heading, ''] + body) + newline + newline


def insert_changelog_entry(text, entry):
    """Place the new section under `# Changelog`, above the previous release."""
    newline = newline_of(text)
    start = text.find('# Changelog')
    if start < 0:
        raise ValueError('CHANGELOG.md has no "# Changelog" heading.')
    position = text.find(newline, start)
    if position < 0:
        return text + newline + newline + entry
    position += len(newline)
    while text.startswith(newline, position):
        position += len(newline)
    return text[:position] + entry.replace('\n', newline) + text[position:]


def release_body(repository, version, build, notes, asset, size, digest):
    from publish_beta_mirror import beta_download_url
    lines = [f'StreamSports {version} beta, build {build}.', '']
    lines += [f'- {note}' for note in notes]
    lines += [
        '',
        '## Installing',
        '',
        f'Download `{asset}` below and open it on the device, or sideload it with '
        f'`adb install -r {asset}`. It installs over the previous build without losing '
        'playlists or settings.',
        '',
        'This release is a beta prerelease. Testers on the Early channel are offered it via:',
        '',
        beta_download_url(repository),
        '',
        'The stable address keeps serving the newest promoted build only:',
        '',
        latest_download_url(repository),
        '',
        '## Checksum',
        '',
        f'SHA-256  {digest}',
        '',
        f'{size} bytes',
    ]
    return '\n'.join(lines)


def git(root, *arguments, check=True):
    result = subprocess.run(['git', *arguments], cwd=root, capture_output=True,
                            text=True, check=False)
    if check and result.returncode != 0:
        raise ValueError(f"git {arguments[0]} failed: {result.stderr.strip()}")
    return result


def uncommitted_paths(root):
    """Tracked changes a release commit would silently leave behind."""
    paths = []
    for line in git(root, 'status', '--porcelain').stdout.splitlines():
        if line.startswith('??'):
            continue
        path = line[3:].strip().strip('"')
        if path in GENERATED:
            continue
        paths.append(path)
    return paths


def build_command(version, build):
    """The build names itself, so the APK cannot disagree with the release."""
    return BUILD_COMMAND.format(version=version, build=build)


def build(root, version, build):
    executable = shutil.which('bash')
    if executable is None:
        raise ValueError('bash is required to run the Flutter build.')
    command = build_command(version, build)
    print(f'$ {command}')
    if subprocess.run([executable, '-c', command], cwd=root).returncode != 0:
        raise ValueError('The release build failed.')


def badging_tool():
    """aapt2/aapt, for reading the version an APK was built with."""
    for name in ('aapt2', 'aapt2.exe', 'aapt', 'aapt.exe'):
        found = shutil.which(name)
        if found:
            return found
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    if sdk:
        candidates = sorted(Path(sdk).glob('build-tools/*/aapt2*'), reverse=True)
        for candidate in candidates:
            if candidate.suffix in ('', '.exe') and candidate.is_file():
                return str(candidate)
    return None


def apk_version(apk):
    """(versionName, versionCode) from the APK's manifest, or None if unreadable.

    The label baked into the artifact is the only proof of what a published
    APK is; the checkout's pubspec says what the next release should be.
    """
    tool = badging_tool()
    if tool is None:
        return None
    result = subprocess.run([tool, 'dump', 'badging', str(apk)], capture_output=True,
                            text=True, check=False)
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        if line.startswith('package:'):
            match = PACKAGE_LINE.search(line)
            if match:
                return match.group(2), int(match.group(1))
    return None


def check_apk_version(found, version, build):
    """Refuse an APK built for another release."""
    if found is None:
        return
    name, code = found
    if name == version and code == build:
        return
    raise ValueError(
        f'The APK is {name} ({code}), not {version_label(version, build)}. '
        'It was built for an earlier release; rebuild it (drop --skip-build) '
        'or the updater will keep offering this version after it installs.')


def audit(root, apk):
    try:
        result = inspect_apk(apk, private_values(root))
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile) as error:
        raise ValueError(f'Cannot audit {apk.name}.') from error
    print(f"APK: {result['apk_bytes']} bytes, {result['entry_count']} entries, "
          f"runtimes {', '.join(result['complete_abis']) or 'none'}")
    for item in result['findings'][:50]:
        print(f"  {item['entry']}:{item['line']} [{item['rule']}]")
    return result


def restore_generated(root):
    present = [path for path in GENERATED if (root / path).exists()]
    if present:
        git(root, 'checkout', '--', *present, check=False)


def publish_versioned(token, repository, tag, title, body, apk, asset):
    """Create the prerelease and attach the APK, then read back what GitHub stored."""
    status, existing = call(token, f'{API}/repos/{repository}/releases/tags/{tag}')
    if status == 200:
        raise ValueError(f'{tag} already has a release; nothing was published.')
    if status != 404:
        raise failure('look up the release tag', status, existing)
    status, release = call(token, f'{API}/repos/{repository}/releases', 'POST', {
        'tag_name': tag, 'name': title, 'body': body,
        'draft': False, 'prerelease': True})
    if status not in (200, 201):
        raise failure('create the release', status, release)
    data = apk.read_bytes()
    upload = release['upload_url'].split('{')[0] + '?name=' + urllib.parse.quote(asset)
    status, uploaded = call(token, upload, 'POST', body=data,
                            content_type='application/vnd.android.package-archive')
    if status not in (200, 201):
        raise failure('upload the APK', status, uploaded)
    if uploaded.get('state') != 'uploaded' or uploaded.get('size') != len(data):
        raise ValueError('GitHub did not store the APK intact.')
    return release, uploaded


def cut(root, args):
    pubspec_path = root / 'pubspec.yaml'
    changelog_path = root / 'CHANGELOG.md'
    pubspec = read_text(pubspec_path)
    version, build_number = parse_pubspec_version(pubspec)
    if args.version or args.build is not None:
        version = args.version or version
        build_number = build_number if args.build is None else args.build
    else:
        version, build_number = next_release_version(version, build_number)
    tag = tag_name(version, build_number)
    asset = asset_name(version, build_number)
    notes = note_bullets(args.notes if args.notes is not None else
                         (read_text(args.notes_file) if args.notes_file else ''))
    date = args.date or f'{datetime.date.today().day} {datetime.date.today():%B %Y}'
    repository = args.repository
    if repository is None:
        remote = git(root, 'remote', 'get-url', 'origin', check=False).stdout
        if not remote.strip():
            raise ValueError('No origin remote; pass --repository owner/name.')
        repository = repository_slug(remote)

    if git(root, 'tag', '--list', tag).stdout.strip():
        raise ValueError(f'The tag {tag} already exists.')
    leftover = uncommitted_paths(root)
    if leftover and not args.dry_run:
        raise ValueError('Uncommitted tracked changes would be left out of the release: '
                         + ', '.join(leftover))

    branch_now = current_branch(root)
    if branch_now != 'beta' and not getattr(args, 'allow_any_branch', False):
        raise ValueError(
            f"Releases cut from the beta branch; this checkout is on {branch_now or 'a detached HEAD'!r}. "
            'Switch to beta (`git checkout beta`) or pass --allow-any-branch for an emergency cut.')
    if args.dry_run:
        print(f'Release plan for {version_label(version, build_number)}')
        print(f'  branch          beta (this checkout: {branch_now or "?"})')
        print(f'  tag             {tag}')
        print(f'  title           {release_title(version)}')
        print(f'  asset           {asset}')
        print(f'  changelog       ## {version} — {date} ({len(notes)} bullet(s))')
        print(f'  commit          Release {version_label(version, build_number)}')
        print(f'  build           {"reuse existing APK" if args.skip_build else build_command(version, build_number)}')
        print('  audit           tools/audit_apk.py'
              + (' (findings accepted)' if args.accept_audit_findings else ''))
        print(f'  publish         prerelease {tag} with {asset}')
        print('  mirror          beta-latest with StreamSports-early.apk (beta only; stable untouched)')
        print(f'  stable address  {latest_download_url(repository)} (unchanged by this cut)')
        if leftover:
            print('  warning         uncommitted tracked changes: ' + ', '.join(leftover))
        return 0

    # A stopped run must not leave its bump behind: the next cut refuses a dirty
    # tree, so the leftovers would have to be discarded by hand before a retry.
    # Anything that fails before the release commit puts both files back.
    changelog_before = read_text(changelog_path)
    committed = False
    try:
        write_text(pubspec_path, bump_pubspec(pubspec, version, build_number))
        write_text(changelog_path, insert_changelog_entry(
            changelog_before, changelog_entry(version, date, notes)))

        if not args.skip_build:
            build(root, version, build_number)
        apk = root / APK
        if not apk.is_file():
            raise ValueError(f'{APK} is missing; build it first or drop --skip-build.')
        found = apk_version(apk)
        if found is None and args.skip_build:
            print('warning: cannot read the APK version (no aapt2); make sure it '
                  f'was built for {version_label(version, build_number)}.')
        check_apk_version(found, version, build_number)
        if found:
            print(f'APK carries {found[0]} ({found[1]}).')
        result = audit(root, apk)
        if result['findings'] and not args.accept_audit_findings:
            raise ValueError(f"{len(result['findings'])} audit finding(s) need review before "
                             'publishing; pass --accept-audit-findings once you have.')
        size = result['apk_bytes']
        digest = hashlib.sha256(apk.read_bytes()).hexdigest()

        restore_generated(root)
        git(root, 'add', 'pubspec.yaml', 'CHANGELOG.md')
        git(root, 'commit', '-m', f'Release {version_label(version, build_number)}',
            '-m', '\n'.join(f'- {note}' for note in notes))
        committed = True
    finally:
        if not committed:
            write_text(pubspec_path, pubspec)
            write_text(changelog_path, changelog_before)
            # Staged copies come back too, or the tree still reads as dirty.
            git(root, 'add', 'pubspec.yaml', 'CHANGELOG.md', check=False)
    git(root, 'tag', '-a', tag, '-m', f'StreamSports {version_label(version, build_number)}')
    print(f'Committed and tagged {tag}.')

    if args.local:
        print(f'{apk.relative_to(root)}: {size} bytes, sha256 {digest}')
        print('Stopped before pushing; push the branch and the tag when you are ready.')
        return 0

    branch = release_branch(root)
    git(root, 'push', 'origin', f'HEAD:{branch}')
    print(f'Pushed the release commit to {branch}.')
    git(root, 'push', 'origin', tag)
    token = github_token(root)
    body = release_body(repository, version, build_number, notes, asset, size, digest)
    release, uploaded = publish_versioned(
        token, repository, tag, release_title(version), body, apk, asset)
    print(f"Published {release['html_url']} with {uploaded['name']} "
          f"({uploaded['size']} bytes).")
    mirror = publish(root, apk, repository, token)
    print(f"Beta mirror {mirror['action']}: {mirror['address']} "
          f"(beta only; stable-latest untouched).")
    print(f'Released {version_label(version, build_number)}: {release["html_url"]}')
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--notes', help='release notes; one bullet per line')
    parser.add_argument('--notes-file', type=Path, help='file of bullets, one per line')
    parser.add_argument('--version', help='version to release; default bumps the patch')
    parser.add_argument('--build', type=int, help='build number; default bumps by one')
    parser.add_argument('--date', help='changelog date, for example "9 November 2026"')
    parser.add_argument('--repository', help='owner/name; defaults to the origin remote')
    parser.add_argument('--skip-build', action='store_true', help='reuse the APK under build/')
    parser.add_argument('--accept-audit-findings', action='store_true',
                        help='publish after reviewing reported audit findings')
    parser.add_argument('--local', action='store_true',
                        help='stop after the commit and tag, without pushing or publishing')
    parser.add_argument('--allow-any-branch', action='store_true',
                        help='cut from a branch other than beta (emergencies only)')
    parser.add_argument('--dry-run', action='store_true', help='print the plan and write nothing')
    args = parser.parse_args(argv)
    if not args.notes and not args.notes_file:
        parser.error('Release notes are required: --notes TEXT or --notes-file PATH.')
    try:
        return cut(Path(__file__).resolve().parents[1], args)
    except (OSError, ValueError) as error:
        print(f'Release stopped: {error}')
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
