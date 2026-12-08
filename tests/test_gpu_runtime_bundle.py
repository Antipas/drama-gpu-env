"""fetch_env skip/sha/tmp cleanup and GitHub release split/reassembly. No network."""
import os
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FETCH = os.path.join(ROOT, "gpu-ops", "fetch_env.sh")
ONSTART = os.path.join(ROOT, "docker", "gpu-worker", "onstart.sh")
PUBLISH = os.path.join(ROOT, "docker", "gpu-worker", "publish_github_release.sh")


def _bash(script: str, env=None):
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True, env=env)


def _clean_env(**extra):
    env = os.environ.copy()
    for name in ("GH_TOKEN", "GH_REPO", "DP_ENV_REPO", "DP_ENV_TAG", "PART_BYTES", "RELEASE_DIR"):
        env.pop(name, None)
    env.update(extra)
    return env


def _runtime(tmp_path):
    root = tmp_path / "drama-gpu"
    python = root / "venv" / "bin" / "python"
    python.parent.mkdir(parents=True)
    python.write_text("#!/bin/sh\n")
    python.chmod(0o755)
    (root / "READY").write_text("ok\n")
    (root / "onstart.sh").write_text("#!/bin/bash\necho ONSTART\n")
    (root / "onstart.sh").chmod(0o755)
    store = tmp_path / "store"
    store.mkdir()
    return root, store


def _marker(store, repo="owner/name", tag="env-v1", sha="abc"):
    (store / "release").write_text(f"repo={repo}\ntag={tag}\nsha256={sha}\n")


def _fake_bin(tmp_path, name, body):
    path = tmp_path / "bin" / name
    path.parent.mkdir(exist_ok=True)
    path.write_text(body)
    path.chmod(0o755)
    return path


def test_check_sha_deletes_the_file_on_mismatch(tmp_path):
    blob = tmp_path / "env.tar.zst.partial"
    blob.write_bytes(b"not-the-runtime")
    mismatch = _bash(f'''
source {FETCH}
check_sha "{blob}" 0000000000000000000000000000000000000000000000000000000000000000
''')
    assert mismatch.returncode != 0
    assert "sha256 mismatch" in mismatch.stderr
    assert not blob.exists()
    blob.write_bytes(b"not-the-runtime")
    digest = subprocess.check_output(["sha256sum", str(blob)], text=True).split()[0]
    ok = _bash(f'''
source {FETCH}
check_sha "{blob}" {digest}
''')
    assert ok.returncode == 0
    assert blob.is_file()


def test_extract_failure_removes_partial_and_stage(tmp_path):
    store = tmp_path / "store"
    store.mkdir()
    partial = store / "env.tar.zst.partial"
    partial.write_bytes(b"this is not a zstd frame")
    failed = _bash(f'''
source {FETCH}
extract_tree "{partial}" "{store}"
''')
    assert failed.returncode != 0
    assert "extract failed" in failed.stderr
    assert not partial.exists()
    assert list(store.glob("extract.*")) == []


def test_invalid_layout_removes_partial_and_stage(tmp_path):
    store = tmp_path / "store"
    src = tmp_path / "src"
    (src / "drama-gpu" / "not-venv").mkdir(parents=True)
    archive = tmp_path / "bad.tar.zst"
    subprocess.check_call(
        ["tar", "-C", str(src), "-I", "zstd", "-cf", str(archive), "drama-gpu"]
    )
    store.mkdir()
    partial = store / "env.tar.zst.partial"
    partial.write_bytes(archive.read_bytes())
    failed = _bash(f'''
source {FETCH}
extract_tree "{partial}" "{store}"
''')
    assert failed.returncode != 0
    assert "missing drama-gpu runtime" in failed.stderr
    assert not partial.exists()
    assert list(store.glob("extract.*")) == []
    assert not (store / "drama-gpu").exists()


def test_extract_moves_tree_and_deletes_partial(tmp_path):
    store = tmp_path / "store"
    store.mkdir()
    src = tmp_path / "src"
    python = src / "drama-gpu" / "venv" / "bin" / "python"
    python.parent.mkdir(parents=True)
    python.write_text("#!/bin/sh\n")
    python.chmod(0o755)
    main = src / "drama-gpu" / "ComfyUI" / "main.py"
    main.parent.mkdir(parents=True)
    main.write_text("# comfy\n")
    archive = tmp_path / "ok.tar.zst"
    subprocess.check_call(
        ["tar", "-C", str(src), "-I", "zstd", "-cf", str(archive), "drama-gpu"]
    )
    partial = store / "env.tar.zst.partial"
    partial.write_bytes(archive.read_bytes())
    ok = _bash(f'''
source {FETCH}
extract_tree "{partial}" "{store}"
''')
    assert ok.returncode == 0, ok.stderr
    assert not partial.exists()
    assert list(store.glob("extract.*")) == []
    assert not (store / "drama-gpu.prev").exists()
    assert (store / "drama-gpu" / "ComfyUI" / "main.py").is_file()
    assert os.access(store / "drama-gpu" / "venv" / "bin" / "python", os.X_OK)


def test_extract_accepts_venv_python_symlink_that_resolves_only_after_linking(tmp_path):
    # uv venvs point bin/python at /opt/drama-gpu/python/...; on a fresh
    # machine that target does not exist while the tree is still staged.
    store = tmp_path / "store"
    store.mkdir()
    src = tmp_path / "src"
    bindir = src / "drama-gpu" / "venv" / "bin"
    bindir.mkdir(parents=True)
    os.symlink("/nonexistent-drama-gpu/python/bin/python3.12", bindir / "python")
    main = src / "drama-gpu" / "ComfyUI" / "main.py"
    main.parent.mkdir(parents=True)
    main.write_text("# comfy\n")
    archive = tmp_path / "ok.tar.zst"
    subprocess.check_call(
        ["tar", "-C", str(src), "-I", "zstd", "-cf", str(archive), "drama-gpu"]
    )
    partial = store / "env.tar.zst.partial"
    partial.write_bytes(archive.read_bytes())
    ok = _bash(f'''
source {FETCH}
extract_tree "{partial}" "{store}"
''')
    assert ok.returncode == 0, ok.stderr
    assert (store / "drama-gpu" / "venv" / "bin" / "python").is_symlink()
    assert not partial.exists()


def test_skip_runs_before_apt_and_before_any_download(tmp_path):
    root, store = _runtime(tmp_path)
    _marker(store)
    side = tmp_path / "side"
    _fake_bin(tmp_path, "apt-get", f"#!/bin/sh\necho apt >> {side}\nexit 1\n")
    _fake_bin(tmp_path, "curl", f"#!/bin/sh\necho curl >> {side}\nexit 1\n")
    _fake_bin(tmp_path, "aria2c", f"#!/bin/sh\necho aria2 >> {side}\nexit 1\n")
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        DP_ENV_REPO="owner/name",
        DP_ENV_TAG="env-v1",
        DRAMA_ROOT=str(root),
        DRAMA_STORE=str(store),
        DRAMA_LOG=str(tmp_path / "fetch.log"),
        WORKSPACE=str(tmp_path / "workspace"),
    )
    result = _bash(f"source {FETCH}; fetch_env_body", env=env)
    assert result.returncode == 0, result.stderr
    assert "ENV_SKIP" in result.stdout
    assert "ENV_READY" in result.stdout
    assert "ONSTART" in result.stdout
    assert "ENV_SKIP" in result.stdout.split("ENV_READY")[0]
    assert not side.exists()


def test_different_tag_does_not_skip(tmp_path):
    root, store = _runtime(tmp_path)
    _marker(store, tag="env-v1")
    side = tmp_path / "side"
    _fake_bin(tmp_path, "apt-get", f"#!/bin/sh\necho apt >> {side}\nexit 0\n")
    _fake_bin(tmp_path, "curl", f"#!/bin/sh\necho curl >> {side}\nexit 1\n")
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        DP_ENV_REPO="owner/name",
        DP_ENV_TAG="env-v2",
        DRAMA_ROOT=str(root),
        DRAMA_STORE=str(store),
        WORKSPACE=str(tmp_path / "workspace"),
    )
    result = _bash(f"source {FETCH}; fetch_env_body", env=env)
    assert result.returncode != 0
    assert "ENV_SKIP" not in result.stdout
    assert side.read_text().split()[:1] == ["apt"]


def test_bad_repo_does_not_call_apt(tmp_path):
    root, store = _runtime(tmp_path)
    side = tmp_path / "side"
    _fake_bin(tmp_path, "apt-get", f"#!/bin/sh\necho apt >> {side}\nexit 0\n")
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        DP_ENV_REPO="not a repo",
        DP_ENV_TAG="env-v1",
        DRAMA_ROOT=str(root),
        DRAMA_STORE=str(store),
        WORKSPACE=str(tmp_path / "workspace"),
    )
    result = _bash(f"source {FETCH}; fetch_env_body", env=env)
    assert result.returncode != 0
    assert "owner/name" in result.stderr
    assert not side.exists()


def test_apt_failure_is_fatal_when_runtime_is_absent(tmp_path):
    store = tmp_path / "store"
    store.mkdir()
    root = tmp_path / "drama-gpu"
    side = tmp_path / "side"
    _fake_bin(tmp_path, "apt-get", f"#!/bin/sh\necho apt >> {side}\nexit 1\n")
    _fake_bin(tmp_path, "curl", f"#!/bin/sh\necho curl >> {side}\nexit 0\n")
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        DP_ENV_REPO="owner/name",
        DP_ENV_TAG="env-v1",
        DRAMA_ROOT=str(root),
        DRAMA_STORE=str(store),
        WORKSPACE=str(tmp_path / "workspace"),
    )
    result = _bash(f"source {FETCH}; fetch_env_body", env=env)
    assert result.returncode != 0
    assert "runtime is not present" in result.stderr
    assert side.read_text().split() == ["apt", "apt"]


def test_download_url_is_the_public_release_and_comes_after_apt(tmp_path):
    root, store = _runtime(tmp_path)
    side = tmp_path / "side"
    _fake_bin(tmp_path, "apt-get", f"#!/bin/sh\necho apt >> {side}\nexit 0\n")
    _fake_bin(
        tmp_path,
        "curl",
        f"""#!/bin/sh
echo curl >> {side}
echo "$0 $*" >> {side}
exit 1
""",
    )
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        DP_ENV_REPO="owner/name",
        DP_ENV_TAG="env-v1",
        DRAMA_ROOT=str(root),
        DRAMA_STORE=str(store),
        WORKSPACE=str(tmp_path / "workspace"),
    )
    result = _bash(f"source {FETCH}; fetch_env_body", env=env)
    assert result.returncode != 0
    assert "ENV_SKIP" not in result.stdout
    text = side.read_text()
    assert text.splitlines()[0] == "apt"
    assert "https://github.com/owner/name/releases/download/env-v1/SHA256SUMS" in text
    assert "Authorization" not in text


def test_part_sha_mismatch_deletes_the_part_and_the_partial_tarball(tmp_path):
    parts = tmp_path / "parts"
    parts.mkdir()
    part = parts / "drama-gpu-env.tar.zst.part000"
    part.write_bytes(b"abc")
    digest = subprocess.check_output(["sha256sum", str(part)], text=True).split()[0]
    sums = tmp_path / "SHA256SUMS"
    sums.write_text(
        "0000000000000000000000000000000000000000000000000000000000000000  "
        "drama-gpu-env.tar.zst.part000\n"
        f"{digest}  drama-gpu-env.tar.zst\n"
    )
    dest = tmp_path / "env.tar.zst.partial"
    dest.write_bytes(b"stale")
    failed = _bash(f'''
source {FETCH}
verify_parts_and_join "{sums}" "{parts}" "{dest}"
''')
    assert failed.returncode != 0
    assert "sha256 mismatch" in failed.stderr
    assert not part.exists()
    assert not dest.exists()


def test_join_mismatch_deletes_the_reassembled_tarball(tmp_path):
    parts = tmp_path / "parts"
    parts.mkdir()
    part = parts / "drama-gpu-env.tar.zst.part000"
    part.write_bytes(b"hello-runtime")
    digest = subprocess.check_output(["sha256sum", str(part)], text=True).split()[0]
    sums = tmp_path / "SHA256SUMS"
    sums.write_text(
        f"{digest}  drama-gpu-env.tar.zst.part000\n"
        "0000000000000000000000000000000000000000000000000000000000000000  "
        "drama-gpu-env.tar.zst\n"
    )
    dest = tmp_path / "env.tar.zst.partial"
    failed = _bash(f'''
source {FETCH}
verify_parts_and_join "{sums}" "{parts}" "{dest}"
''')
    assert failed.returncode != 0
    assert not dest.exists()
    assert part.is_file()


def test_split_reassemble_and_sums(tmp_path):
    blob = tmp_path / "drama-gpu-env.tar.zst"
    blob.write_bytes(b"abcdefghijklmnopqrstuvwxyz0123456789")
    out = tmp_path / "release"
    env = _clean_env(PART_BYTES="10", RELEASE_DIR=str(out))
    result = subprocess.run(
        ["bash", PUBLISH, "--split-only", str(blob), "env-v1"],
        capture_output=True, text=True, env=env,
    )
    assert result.returncode == 0, result.stderr
    assert "parts=4" in result.stdout
    parts = sorted(out.glob("drama-gpu-env.tar.zst.part*"))
    assert [p.name for p in parts] == [
        "drama-gpu-env.tar.zst.part000",
        "drama-gpu-env.tar.zst.part001",
        "drama-gpu-env.tar.zst.part002",
        "drama-gpu-env.tar.zst.part003",
    ]
    assert all(p.stat().st_size <= 10 for p in parts)
    check = subprocess.run(
        ["sha256sum", "-c", "SHA256SUMS"],
        cwd=out, capture_output=True, text=True,
    )
    # The reassembled name is listed but is not a file in the directory.
    assert "drama-gpu-env.tar.zst.part000: OK" in check.stdout
    joined = tmp_path / "joined.tar.zst"
    ok = _bash(f'''
source {FETCH}
verify_parts_and_join "{out / "SHA256SUMS"}" "{out}" "{joined}"
''')
    assert ok.returncode == 0, ok.stderr
    assert joined.read_bytes() == blob.read_bytes()


def test_publish_requires_token_without_printing_it(tmp_path):
    blob = tmp_path / "drama-gpu-env.tar.zst"
    blob.write_bytes(b"xyz")
    missing = subprocess.run(
        ["bash", PUBLISH, str(blob), "env-v1"],
        capture_output=True, text=True, env=_clean_env(),
    )
    assert missing.returncode != 0
    assert "GH_TOKEN" in missing.stderr
    assert "Traceback" not in missing.stderr

    secret = "leak-THIS-token-value"
    leaked = subprocess.run(
        ["bash", PUBLISH, str(blob), "env-v1"],
        capture_output=True, text=True,
        env=_clean_env(GH_TOKEN=secret),
    )
    combined = leaked.stdout + leaked.stderr
    assert leaked.returncode != 0
    assert "GH_REPO" in combined
    assert secret not in combined


def test_publish_upload_does_not_put_the_token_on_the_command_line(tmp_path):
    blob = tmp_path / "drama-gpu-env.tar.zst"
    blob.write_bytes(b"abcdefghij")
    side = tmp_path / "gh-args"
    _fake_bin(
        tmp_path,
        "gh",
        f"""#!/bin/sh
printf '%s\\n' "$@" >> {side}
exit 0
""",
    )
    secret = "leak-THIS-token-value"
    out = tmp_path / "release"
    env = _clean_env(
        PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}",
        GH_TOKEN=secret,
        GH_REPO="owner/name",
        PART_BYTES="4",
        RELEASE_DIR=str(out),
    )
    result = subprocess.run(
        ["bash", PUBLISH, str(blob), "env-v1"],
        capture_output=True, text=True, env=env,
    )
    assert result.returncode == 0, result.stderr
    recorded = side.read_text()
    assert "release" in recorded
    assert "owner/name" in recorded
    assert secret not in recorded
    assert secret not in result.stdout + result.stderr
    assert "parts=3" in result.stdout


def test_aria2c_is_preferred_when_present(tmp_path):
    side = tmp_path / "side"
    _fake_bin(tmp_path, "aria2c", f"#!/bin/sh\necho aria2 >> {side}\nexit 0\n")
    _fake_bin(tmp_path, "curl", f"#!/bin/sh\necho curl >> {side}\nexit 1\n")
    env = _clean_env(PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}")
    result = _bash(f'source {FETCH}; download_file https://example.invalid/SHA256SUMS "{tmp_path / "out"}"', env=env)
    assert result.returncode == 0, result.stderr
    assert side.read_text().split() == ["aria2"]


def test_onstart_links_venv_and_writes_the_same_python(tmp_path):
    root = tmp_path / "opt" / "drama-gpu"
    python = root / "venv" / "bin" / "python"
    python.parent.mkdir(parents=True)
    python.write_text("#!/bin/sh\n")
    python.chmod(0o755)
    (root / "READY").write_text("pi_h3=not_included\n")
    workspace = tmp_path / "workspace"
    real_venv = workspace / "venv"
    real_venv.mkdir(parents=True)
    (real_venv / "pyvenv.cfg").write_text("home = elsewhere\n")
    env_file = tmp_path / "etc" / "environment"
    env_file.parent.mkdir()
    env_file.write_text("PATH=/usr/bin\nDP_PYTHON=/usr/bin/python3\nDP_PREBUILT=0\n")
    profile = tmp_path / "profile.d" / "drama-gpu.sh"
    env = _clean_env(
        DRAMA_ROOT=str(root),
        WORKSPACE=str(workspace),
        DP_ENV_FILE=str(env_file),
        DP_PROFILE_SNIPPET=str(profile),
    )
    result = subprocess.run(["bash", ONSTART], capture_output=True, text=True, env=env)
    assert result.returncode == 0, result.stderr
    link = workspace / "venv"
    assert link.is_symlink()
    assert os.path.realpath(link) == os.path.realpath(root / "venv")
    text = env_file.read_text()
    assert text.count("DP_PYTHON=") == 1
    assert f"DP_PYTHON={root}/venv/bin/python" in text
    assert "DP_PREBUILT=1" in text
    assert "PATH=/usr/bin" in text


def test_repo_has_no_r2_uploader_or_token_material():
    banned = [
        "boto3",
        "cloudflare",
        "presigned",
        "upload_r2",
        "R2_ACCOUNT",
        "R2_BUCKET",
        "DP_ENV_URL",
        "DP_ENV_SHA256",
        "X-Amz-" + "Signature",
        "AKIA",
        "ghp_",
        "github_pat_",
        "BEGIN OPENSSH PRIVATE KEY",
    ]
    roots = [
        os.path.join(ROOT, "docker"),
        os.path.join(ROOT, "gpu-ops"),
        os.path.join(ROOT, "README.md"),
        os.path.join(ROOT, ".github"),
    ]
    skip = {"requirements.lock", "smoke.sh"}
    files = []
    for root in roots:
        if os.path.isfile(root):
            files.append(root)
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [name for name in dirnames if name != "__pycache__"]
            for name in filenames:
                if name in skip or name.endswith(".pyc"):
                    continue
                files.append(os.path.join(dirpath, name))
    hits = []
    for path in files:
        text = open(path, encoding="utf-8", errors="ignore").read()
        for needle in banned:
            if needle in text:
                hits.append(f"{path}: {needle}")
    assert hits == []
    assert not os.path.exists(os.path.join(ROOT, "docker", "gpu-worker", "upload_r2.py"))
