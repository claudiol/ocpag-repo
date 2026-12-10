#!/usr/bin/env python3
"""Check an ocpag variables file for mistakes oc-mirror rejects.

yamllint accepts a file that is valid YAML. oc-mirror still fails when an
additional image has neither a tag nor a digest, when the marketplace index
is listed for 4.22 or newer, or when authfile is not an absolute path.

  scripts/check-variables.py ocp4_22_variables.yml
"""

import sys

try:
    import yaml
except ImportError:
    sys.stderr.write("PyYAML is required. It is installed with ansible-core.\n")
    sys.exit(1)

ADDITIONAL_IMAGES = (
    "desired_redhat_operators_additional_images",
    "desired_community_operators_additional_images",
    "desired_certified_operators_additional_images",
)
OPERATORS = (
    "desired_redhat_operators",
    "desired_community_operators",
    "desired_certified_operators",
)


def image_problem(ref):
    """Return an error string when oc-mirror cannot parse the reference."""
    if not isinstance(ref, str) or not ref.strip():
        return "image name is empty"
    if ref != ref.strip():
        return "image name has leading or trailing space"
    if "@" in ref:
        digest = ref.split("@", 1)[1]
        algo, sep, value = digest.partition(":")
        if not sep or not algo or not value:
            return "digest is empty"
        return None
    # A tag is the final ":value" that does not contain a slash. A colon
    # inside the registry host, such as localhost:5000/repo, is not a tag.
    if ":" in ref:
        tag = ref.rsplit(":", 1)[1]
        if "/" not in tag and tag:
            return None
        if "/" not in tag and not tag:
            return "tag is empty"
    return "tag and digest are empty"


def catalog_version(value):
    """Return (major, minor) for an olm_catalog_version such as 4.22."""
    if not isinstance(value, str):
        value = str(value) if value is not None else ""
    parts = value.split(".")
    if len(parts) < 2 or not parts[0].isdigit() or not parts[1].isdigit():
        return None
    return int(parts[0]), int(parts[1])


def check(path, data):
    errors = []

    def fail(message):
        errors.append("%s: %s" % (path, message))

    if not isinstance(data, dict):
        fail("the file must be a mapping of variables")
        return errors

    for key in ADDITIONAL_IMAGES:
        images = data.get(key) or []
        if not isinstance(images, list):
            fail("%s must be a list" % key)
            continue
        for index, item in enumerate(images):
            if not isinstance(item, dict) or "name" not in item:
                fail("%s[%d] needs a name" % (key, index))
                continue
            problem = image_problem(item.get("name"))
            if problem:
                fail("%s[%d] %r: %s" % (key, index, item.get("name"), problem))

    version = catalog_version(data.get("olm_catalog_version"))
    if version is not None and version >= (4, 22):
        for key in ADDITIONAL_IMAGES:
            for index, item in enumerate(data.get(key) or []):
                name = item.get("name") if isinstance(item, dict) else ""
                if isinstance(name, str) and "redhat-marketplace-index" in name:
                    fail(
                        "%s[%d] lists redhat-marketplace-index, which is not "
                        "published for %s"
                        % (key, index, data.get("olm_catalog_version"))
                    )

    mirror = data.get("oc_mirror_config") or {}
    if isinstance(mirror, dict):
        authfile = mirror.get("authfile")
        if isinstance(authfile, str) and (
            not authfile.startswith("/") or authfile.startswith("~")
        ):
            fail(
                "oc_mirror_config.authfile must be an absolute path, not %r"
                % authfile
            )
        cache_dir = mirror.get("cache_dir")
        destination = data.get("destination")
        if (
            isinstance(cache_dir, str)
            and isinstance(destination, str)
            and cache_dir.rstrip("/") == destination.rstrip("/")
        ):
            fail("oc_mirror_config.cache_dir is the same directory as destination")

    for key in ("pull_secret_path",):
        value = data.get(key)
        if isinstance(value, str) and (not value.startswith("/") or "~" in value):
            fail("%s must be an absolute path, not %r" % (key, value))

    for key in OPERATORS:
        packages = data.get(key) or []
        if not isinstance(packages, list):
            fail("%s must be a list" % key)
            continue
        for index, item in enumerate(packages):
            if not isinstance(item, dict) or not str(item.get("name") or "").strip():
                fail("%s[%d] needs a name" % (key, index))
                continue
            channel = item.get("channel")
            if isinstance(channel, str) and channel != channel.strip():
                fail("%s[%d] channel %r has leading or trailing space" % (key, index, channel))

    return errors


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        sys.stderr.write("Usage: scripts/check-variables.py VARIABLES.yml [VARIABLES.yml ...]\n")
        return 0 if len(argv) > 1 and argv[1] in ("-h", "--help") else 1

    errors = []
    for path in argv[1:]:
        try:
            with open(path, encoding="utf-8") as handle:
                data = yaml.safe_load(handle)
        except OSError as exc:
            errors.append("%s: %s" % (path, exc))
            continue
        except yaml.YAMLError as exc:
            errors.append("%s: %s" % (path, exc))
            continue
        errors.extend(check(path, data))

    if errors:
        sys.stderr.write("\n".join(errors) + "\n")
        return 1
    for path in argv[1:]:
        print("%s: ok" % path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
