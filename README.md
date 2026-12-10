Openshift 4 Offline Bundle Generation Tool
=========

[![Ansible](https://img.shields.io/github/actions/workflow/status/claudiol/ocpag-repo/ci.yml?branch=main&job=ansible&label=Ansible)](https://github.com/claudiol/ocpag-repo/actions/workflows/ci.yml)
[![Secrets](https://img.shields.io/github/actions/workflow/status/claudiol/ocpag-repo/ci.yml?branch=main&job=secrets&label=Secrets)](https://github.com/claudiol/ocpag-repo/actions/workflows/ci.yml)

Generates an Openshift dependency bundle for desired cloud, execution platform, and latest version. This is used to aggregate dependencies from all of the various Red Hat official resources. You choose how to compress/package the directory contents.

The playbooks write that content under `destination` on disk. Run `generate-bundle.yml` when you also want self-extracting `.run` installers. This repository does not publish pre-built bundles.

This tool will not assume simultaneous contiguous access to a destination image repository. This tool is used to produce local disk content only.

This tool will not create or fill an image registry for you.

Continuous integration
--------------

A push or a pull request runs the Ansible job and the secret scan together. A newer push to the same branch cancels the run already in progress. Renovate runs every Monday at 12:00 UTC, and it can be started from the Actions tab.

The Ansible job installs `requirements.txt` and `requirements-dev.txt`, syntax-checks the playbooks, and runs `ansible-lint` and `yamllint`. The secret scan is Gitleaks across the git history. `.env`, `pull-secret.txt`, and `gh_actions_variables.yml` must stay untracked.

Pre-reqs
--------------

* Ansible
* Makeself - makeself.noarch
* kubernetes.core 2.3.2  
* python3-boto.noarch
* containers.podman collection, only when `container_images_download` is true. Syntax-check still needs it installed.

On a machine that is not RHEL 9, run the playbooks from the controller image below. The host then only needs Podman 4.3 or newer.

Controller image
--------------

`container/Containerfile` builds a UBI 9 image that runs this repository. The git tree is not copied into the image. `container/ocpag.sh` mounts the working directory and your home directory, then runs the command you pass as your own user.

### Why this image exists

The playbooks execute Red Hat's Linux `oc-mirror`. That binary is built for RHEL. On Fedora 44 it exits immediately with:

```
oc-mirror: error while loading shared libraries: libgpgme.so.11: cannot open shared object file
```

Red Hat does not publish a Fedora build. Installing a different `oc-mirror` on the host `PATH` does not fix the mirror step, because `openshift-content-mirror` downloads `oc-mirror.tar.gz` for `desired_ocp_version` into the bundle and runs `{{ destination }}/bin/oc-mirror`. Operator discovery also calls `oc-mirror` from `PATH` (`oc-mirror list releases`).

The image is the RHEL 9 library environment those binaries expect. It also installs `gpgme`, which provides `libgpgme.so.11`, so an older `oc-mirror` tarball downloaded for an earlier `desired_ocp_version` can start. The OpenShift 4.22 RHEL 9 client in the image itself only needs glibc.

Ansible core 2.20 needs Python 3.11 or newer. UBI 9's system Python is 3.9, so Ansible is installed into a Python 3.12 virtualenv at `/opt/ocpag`. `python3` on `PATH` is that interpreter, which gives `scripts/mirror-to-registry.sh` PyYAML.

`container_images_download` stays false for the normal path. This image does not contain Podman, so leave that flag false. The `containers.podman` collection is installed so playbook parsing can resolve `containers.podman.podman_save`.

### What the image contains

| Piece | Source | Purpose |
|--|--|--|
| `oc`, `kubectl` | `stable-4.22` `openshift-client-linux-amd64-rhel9.tar.gz` | Client binaries on `PATH` |
| `oc-mirror` | `stable-4.22` `oc-mirror.rhel9.tar.gz` | `oc-mirror list releases` and any direct client use |
| `gpgme` | UBI 9 | `libgpgme.so.11` for older `oc-mirror` archives the playbook downloads |
| `ansible-core` 2.20.1 | PyPI, Python 3.12 venv | Runs the playbooks |
| `containers.podman` 1.20.2 | Ansible Galaxy, `/usr/share/ansible/collections` | Module resolution during the run |
| `makeself` 2.5.0 | GitHub tag `release-2.5.0` | Self-extracting `.run` files from `generate-bundle.yml` |
| `curl` | UBI `curl-minimal` | Version lookups in the fact playbooks |

### Build and push

Log in to the registry that will store the image, then build. `--push` uploads that tag after the build succeeds.

```
podman login quay.io
container/build.sh quay.io/<namespace>/ocpag:4.22
container/build.sh quay.io/<namespace>/ocpag:4.22 --push
```

`container/build.sh` options:

| Option | Description |
|--|--|
| image name | Tag to create. Required unless `OCPAG_IMAGE` is set. Example: `quay.io/<namespace>/ocpag:4.22` |
| `OCPAG_IMAGE` | Same tag, read from the environment when no image name is given on the command line |
| `--push` | Run `podman push` on the tag after the build |
| `--build-arg KEY=VALUE` | Passed through to `podman build`. Repeat for each argument |
| `-h`, `--help` | Print usage and exit |

Build arguments accepted by `container/Containerfile`. Each has a default, so a normal build does not need any of them.

| Build argument | Default | Effect |
|--|--|--|
| `OCP_CHANNEL` | `stable-4.22` | Client channel under `mirror.openshift.com`. `oc`, `kubectl`, and `oc-mirror` are the RHEL 9 archives from that channel, checked against its `sha256sum.txt` |
| `ANSIBLE_CORE_VERSION` | `2.20.1` | `ansible-core` version installed in the virtualenv. Keep this aligned with `requirements.txt` |
| `PODMAN_COLLECTION_VERSION` | `1.20.2` | `containers.podman` collection version |
| `MAKESELF_VERSION` | `2.5.0` | makeself release installed as `/usr/local/bin/makeself` |

```
container/build.sh quay.io/<namespace>/ocpag:4.22 \
  --build-arg OCP_CHANNEL=stable-4.22 \
  --build-arg ANSIBLE_CORE_VERSION=2.20.1
```

The same build without the helper:

```
podman build -f container/Containerfile \
  --build-arg OCP_CHANNEL=stable-4.22 \
  -t quay.io/<namespace>/ocpag:4.22 \
  container
podman push quay.io/<namespace>/ocpag:4.22
```

### Run

Set `OCPAG_IMAGE` to the tag you pushed, then put the command after `container/ocpag.sh`. The script has no other flags. Podman 4.3 or newer is required.

```
export OCPAG_IMAGE=quay.io/<namespace>/ocpag:4.22

container/ocpag.sh ansible-playbook generate.yml -e @my_variables.yml
container/ocpag.sh ./create-bundle.sh my_variables.yml
container/ocpag.sh ./scripts/mirror-to-registry.sh --vars my_variables.yml
container/ocpag.sh ./scripts/mirror-to-registry.sh --vars my_variables.yml --only release --dry-run
container/ocpag.sh oc-mirror version
container/ocpag.sh bash
```

`ocpag.sh` always applies this Podman invocation:

| Behavior | Detail |
|--|--|
| Image pull | `--pull=newer` |
| Lifetime | `--rm` and an interactive TTY |
| SELinux | `--security-opt label=disable`, so the Fedora host can read and write the mounted repo |
| Open files | `--ulimit nofile=65536:65536` for large `oc-mirror` runs |
| User | `--userns keep-id` with your uid and gid, so files created in the bundle stay owned by you |
| Work directory | The directory where you launched the script, mounted at the same path |
| Home | `$HOME` mounted at the same path. This is how `~/.docker/config.json` and a pull secret under your home directory stay visible |
| Podman login | `$XDG_RUNTIME_DIR` mounted read-only. `oc-mirror` reads `$XDG_RUNTIME_DIR/containers/auth.json` from that directory |
| Trust store | Host `/etc/pki` when `/etc/pki/tls` exists, otherwise `/etc/ssl`, otherwise `/usr/share/ca-certificates`, mounted read-only |
| Already inside a container | The script skips Podman and executes the command directly |

Environment variables forwarded into the container when they are set on the host:

| Variable | Used for |
|--|--|
| `ANSIBLE_STDOUT_CALLBACK` | Ansible output format |
| `KUBECONFIG` | Client configuration. Keep the file under `$HOME` so the mount can see it |
| `http_proxy`, `https_proxy`, `no_proxy` | Outbound downloads |
| `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` | Same proxy settings, uppercase form |

`destination`, `oc_mirror_config.cache_dir`, `pull_secret_path`, `bundle_destination_dir`, and `oc_mirror_config.authfile` must sit under `$HOME`, under the directory you launched from, or under `$XDG_RUNTIME_DIR`. Those are the paths mounted into the container.

`oc_mirror_config.authfile` is an absolute path. Ansible runs `oc-mirror` without a shell, so `~/.docker/config.json` is not expanded and is not read. Set it to the OpenShift pull secret, the same file as `pull_secret_path`. Download that secret from the [Red Hat Hybrid Cloud Console](https://console.redhat.com/openshift/install/pull-secret). Its `auths` entries must include `quay.io`. The release images are pulled from `quay.io/openshift-release-dev/ocp-release`. A Podman login to `registry.redhat.io` is stored in `$XDG_RUNTIME_DIR/containers/auth.json` and does not authorize that pull. `ocpag.sh oc-mirror list operators` can use the Podman file when you pass it with `--authfile`. The playbook does not. Leave this pull secret in place for the download. A push uses a separate robot auth file, passed to `scripts/mirror-to-registry.sh` with `--authfile`.

Playbook Variables
--------------

There is an example yaml file under examples/my_variables.yaml that you can use.

<br />

| Variable | Options | Description | Default Value |
|--|--|--|--|
| **cloud_selection** (*string*) | *aws, gcp, openstack, azure, rhv, vmware, metal* | Selects the appropriate target image to download from the latest releases image repository. | aws |
| **destination** (*string*) |  | Local path where you want the image to be saved. Can be a directory, or an absolute file path. |  |
| **desired_os_platform** (*string*)| *linux, macos, windows* | Which type of operating system you want to download binaries such as *oc* and *openshift-install* for. | linux |
| **desired_ocp_version** (*string*)| 4.6.8 or stable-4.11 | Version of Openshift to target for pulling dependencies |  |
| **desired_archive_size** (*string*)| 4 | Archive size in GiB passed to oc-mirror for size of tar balls created |  |
| **pull_secret_path** (*string*) | absolute path | OpenShift pull secret from the Red Hat Hybrid Cloud Console. `oc adm release extract` reads this path. |  |
| **bundle_destination_dir** (*string*) | | Temporary directory where self-extracting bundles will be created | |
| **openshift_full_channel** (*bool*) | | Whether you want the full channel or not as an oc-mirror option ||
| **openshift_min_version** || oc-mirror optional: min value for OpenShift version ||
| **openshift_max_version** || oc-mirror optional: max value for OpenShift version ||
| **openshift_shortest_path** || oc-mirror optional: Tell oc-mirror to use shortest path ||
| **olm_catalog_version** || Version of OLM catalog to use for operators ||
| **operator_full_catalogs** || Per-catalog switch for oc-mirror v2. Keys are `redhat`, `community`, and `certified`. A `true` value mirrors every package in that catalog at the head of each channel. Set the matching package list to `[]`. | all false |
| **olm_debug**           || Debug flag to show OLM versions during run ||
| **desired_redhat_operators** || Red Hat packages to mirror when `operator_full_catalogs.redhat` is false. Set to `[]` when that key is true. | *name*, *channel* |
| **desired_redhat_operators_additional_images** || Extra images copied with the Red Hat catalog. Still used when `redhat` is true. | *name* |
| **desired_community_operators** || Community packages to mirror when `operator_full_catalogs.community` is false. Set to `[]` when that key is true. | *name*, *channel* |
| **desired_community_operators_additional_images** || Extra images copied with the community catalog. Still used when `community` is true. | *name* |
| **desired_certified_operators** || Certified packages to mirror when `operator_full_catalogs.certified` is false. Set to `[]` when that key is true. | *name*, *channel* |
| **desired_certified_operators_additional_images** || Extra images copied with the certified catalog. Still used when `certified` is true. | *name* |
| **oc_mirror_config** || oc-mirror settings. `api_version` is `v1` or `v2`. `cache_dir` is the v2 cache directory. `authfile` is the absolute path of the OpenShift pull secret and must contain `quay.io`. Do not use `~`. `storage.local` or `storage.registry` selects where v1 metadata is written. `push.registry` and `push.repository_prefix` are read by `scripts/mirror-to-registry.sh`. ||
| **container_images_download** (*bool*) || When true, save listed container images with podman into the bundle | false |

<br />

Operator catalogs
--------------

The operator roles mirror three catalogs. `olm_catalog_version` supplies the version tag:

* `registry.redhat.io/redhat/redhat-operator-index:v{{ olm_catalog_version }}`
* `registry.redhat.io/redhat/certified-operator-index:v{{ olm_catalog_version }}`
* `registry.redhat.io/redhat/community-operator-index:v{{ olm_catalog_version }}`

Set `oc_mirror_config.api_version` to `v2`. v2 reads `cache_dir` and `authfile` and does not use `storageConfig`.

To mirror every package in a catalog, set that catalog's key to `true` and set its package list to `[]`. The v2 template then names the catalog and omits `packages`, which mirrors every package at the head of each channel. `name` and `channel` entries left in the list are ignored. The matching `*_additional_images` list is still copied.

```yaml
operator_full_catalogs:
  redhat: true
  community: true
  certified: true

desired_redhat_operators: []
desired_community_operators: []
desired_certified_operators: []
```

Leave a key `false` and list the packages to mirror for that catalog only. An empty package list with that key set to `false` mirrors no packages from the catalog. The matching additional-image list is still copied, including the catalog index when it is listed there.

```yaml
operator_full_catalogs:
  redhat: false
  community: false
  certified: false

desired_redhat_operators:
  - name: advanced-cluster-management
    channel: release-2.12
desired_community_operators:
  - name: patterns-operator
    channel: fast
desired_certified_operators:
  - name: <certified package name>
    channel: <channel name>
```

This does not set `full: true`. That field copies every historical bundle of every channel and is a much larger mirror.

The roles do not add `redhat-marketplace-index`. Older variable files list it under `desired_redhat_operators_additional_images`. Red Hat publishes that index through `v4.21` and does not publish `v4.22` or later. When `olm_catalog_version` is `4.22` or newer, omit `registry.redhat.io/redhat/redhat-marketplace-index` from the additional images. If it is listed, `oc-mirror` tries to copy a tag that does not exist and the mirror fails.

`oc-mirror --v2 list operators --catalogs --version=4.22` still checks the marketplace catalog and prints `Invalid catalog reference "registry.redhat.io/redhat/redhat-marketplace-index:v4.22"`. The other three catalogs in that output are valid.

Use Guide
--------------

Write the values for the OpenShift version you want into a variables file, then run the playbooks below. Check the file first with `scripts/check-variables.py ocp4_22_variables.yml`. It reports additional images that have neither a tag nor a digest, a marketplace index for 4.22 or newer, an authfile or pull secret that is not an absolute path, a cache directory that is the same as the bundle directory, and operator entries with a missing name or a padded channel.

On a machine that is not RHEL 9, set `OCPAG_IMAGE` and prefix each command below with `container/ocpag.sh`. The Controller image section above has the build, push, and run options.

<br />

**Recommended**: Write desired values to a variables YAML file, then input through `--extra-vars`. This can be automated.

```yaml
cat > my_variables.yml << EOF
###################################
#
# Variables for OpenShift Images gathering
#
###################################

#
# Cloud selection
#
cloud_selection: aws

#
# Destination directory where you want all the binaries and images to be placed.
#
destination: /home/claudiol/work/bundle-4.11

#
# Platform target
#
desired_os_platform: linux

#
# Version of OpenShift needed.  Valid values are: stable-4.X or 4.X.X
#
#desired_ocp_version: "stable-4.12"
desired_ocp_version: "4.11.34"
container_images_download: false

oc_mirror_config:
  api_version: "v2"
  cache_dir: /home/claudiol/work/bundle/cache
  # Absolute path of the OpenShift pull secret. Must include quay.io. Do not use ~.
  authfile: /home/claudiol/work/oc-mirror/pull-secret.txt
  storage:
    local:
      enabled: true
    registry:
      enabled: false

#
# Path to the OpenShift Pull Secret
#
pull_secret_path: /home/claudiol/work/oc-mirror/pull-secret.txt


#
# Temporary directory where self-extracting bundles will be created
#
bundle_destination_dir: /home/claudiol/temp-4.11

###################################
# oc-mirror variables
###################################

#
# oc-mirror archive size
#
desired_archive_size: 4

#
# Whether you want the full channel or not
#
openshift_full_channel: false

#
# Minimal version for OpenShift
#
openshift_min_version:

#
# Max version for OpenShift
#
openshift_max_version: 

#
# Shortest path
#
openshift_shortest_path: false

#
# Mirror every package in a catalog (channel heads only).
# When a key is true, set the matching package list to [].
#   redhat:    desired_redhat_operators: []
#   community: desired_community_operators: []
#   certified: desired_certified_operators: []
#
operator_full_catalogs:
  redhat: false
  community: false
  certified: false

###################################
# 
# Operator Section
#
# Variables for Operator Images
#
###################################

#
# OLM version
#
olm_catalog_version: "4.11"
olm_debug: false

# 
# Operators from the redhat-operators catalog.
# When operator_full_catalogs.redhat is true, set this to [].
desired_redhat_operators: 
  - name: advanced-cluster-management
    channel: release-2.7
  - name: openshift-gitops-operator
    channel: latest

#
# Additional images needed
#
desired_redhat_operators_additional_images:
  - name: registry.redhat.io/redhat/redhat-operator-index:v4.11
  # Published through v4.21. Omit this image when olm_catalog_version is 4.22 or later.
  - name: registry.redhat.io/redhat/redhat-marketplace-index:v4.11
  - name: registry.redhat.io/redhat/certified-operator-index:v4.11
  - name: registry.access.redhat.com/ubi8/httpd-24:1-226
  - name: registry.connect.redhat.com/hashicorp/vault:1.12.1-ubi
  - name: registry.redhat.io/ansible-automation-platform-23/ee-supported-rhel8:latest
  - name: ghcr.io/external-secrets/external-secrets:v0.8.1-ubi
  - name: registry.access.redhat.com/ubi8/ubi-minimal:latest
  - name: quay.io/hybridcloudpatterns/utility-container:latest

#
# 
# Operators from the community-operators catalog.
# When operator_full_catalogs.community is true, set this to [].
desired_community_operators:
  - name: patterns-operator
    channel: fast
  - name: vault-config-operator
    channel: alpha
  - name: external-secrets-operator
    channel: alpha

#
# Additional images needed
#
desired_community_operators_additional_images:
  - name: registry.redhat.io/redhat/community-operator-index:v4.11


#
# 
# Operators from the certified-operators catalog.
# When operator_full_catalogs.certified is true, set this to [].
desired_certified_operators: []

#
# Additional images needed
#
desired_certified_operators_additional_images:
  - name: registry.redhat.io/redhat/certified-operator-index:v4.11
EOF

ansible-playbook generate.yml --extra-vars "@my_variables.yml"
```

<br />

**Alternative**: Run the playbook as needed, and provide the inputs to the prompts. This is preferred for direct or manual use as a field tool with no preparation.

```
➜  $ ./create-bundle.sh my_variables.yml
Generating OpenShift images ... done
Generating Red Hat OpenShift operators ... done
Generating Community OpenShift operators ... done
Generating Certified OpenShift operators ... done
Generating OpenShift self-extracting bundles ... done  
```

<br />

Install the mirror registry on the VM with `scripts/install-mirror-registry.sh`. Run that script on the VM, not inside the ocpag container. Generate the initial Quay password and save the printed value. The script does not print it again.

```bash
export MIRROR_REGISTRY_PASSWORD=$(openssl rand -hex 8)
echo "$MIRROR_REGISTRY_PASSWORD"
scripts/install-mirror-registry.sh
```

`openssl rand -hex 8` creates a 16-character password. The installer uses it for the initial user, `init` unless `MIRROR_REGISTRY_USER` is set.

Create one Quay organization per environment, then one robot in each organization. Dev is the only organization filled from the internet. QA and Prod are a later push of the same disk bundle, so the digests match and those environments can lag behind Dev.

```bash
export MIRROR_REGISTRY_PASSWORD='the-init-user-password'
scripts/create-quay-organizations.sh
scripts/create-quay-robots.sh
```

`scripts/create-quay-organizations.sh` creates `ops_dev`, `ops_qa`, and `ops_prod`. `scripts/create-quay-robots.sh` creates a robot named `mirror` in each one (`ops_dev+mirror`, `ops_qa+mirror`, `ops_prod+mirror`), adds it to a team named `mirror` with the admin role, and writes the auth files. Quay returns the robot token only in that create response. The script does not print the token.

The auth files are `$HOME/.quay-ops_dev.json`, `$HOME/.quay-ops_qa.json`, and `$HOME/.quay-ops_prod.json`. An auth file holds one login per registry host. All three organizations are on the same host and port, so the robots cannot share `~/.docker/config.json` or `$XDG_RUNTIME_DIR/containers/auth.json`. The next login would replace the previous robot.

If the robots already exist, set `MIRROR_REGISTRY_ROBOT` to the short name you used and write the files from the saved tokens. The script prompts once per organization and does not print the token.

```bash
export MIRROR_REGISTRY_ROBOT='mirror'
scripts/create-quay-authfiles.sh
```

`scripts/create-quay-robots.sh --regenerate` replaces an existing token and rewrites the auth file. The previous token stops working.

Publish with the robot file for that organization. `--prefix` must be the organization the robot belongs to. `--authfile` overrides the pull secret for that command only.

```bash
scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_dev.json" --prefix ops_dev
scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_qa.json" --prefix ops_qa
scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_prod.json" --prefix ops_prod
```

The release catalog is pushed with `--parallel-images` and `--parallel-layers` (default 1). Operator catalogs are not throttled. Catalogs missing from the bundle are skipped. `--only release` limits one push to the release images.

<br />

Bundle Contents
--------------

The contents of the openshift bundles consists of the following:

* Red Hat CoreOS Image | RHCOS is the only supported operating system for OpenShift Container Platform control plane, or master, machines. RHCOS is the default operating system for all cluster machines.
    - [RHCOS Image Release Repository](https://mirror.openshift.com/pub/openshift-v4/dependencies/rhcos/latest/)
* OpenShift Container Images
    - [Official OpenShift Released Images on Quay](https://quay.io/repository/openshift-release-dev/ocp-release?tab=tags)
    - NOTE: You will need to use the oc command to mirror the image contents
* Archived Container Images (.tar)
    - `registry.tar` | Docker-Registry for standing up a temporary external hosted service for bootstrapping the container images into RHCOS nodes
    - `nginx.tar` | Webserver for privately serving .ign Ignition files which are transpiled from the installer
* Optional Tertiary cloud dependencies. These are determined by each cloud provider and their specific needs for enabling image upload/import.
    - see [this link for AWS](https://docs.aws.amazon.com/vm-import/latest/userguide/vmimport-image-import.html) for an example of why these templates are included. (`vmimport-role.json` and `vmimport-policy.json`)
* An appropriate CLI binary per cloud target selection (awscli for AWS, azure-cli python venv for Azure, gcloud-sdk for GCloud/GCP, etc.) Most cloud targets which have native ansible modules available as an interface, are excluded as an opinion. 
    - Azure-CLI is included as a python virtual environment. At time of writing, they did not have a method for sourcing a portable executable such as a static ELF binary. A python virtual environment was compiled and provided by our project maintainers for convenience.
* `oc` binary which is also used to perform the mirroring operation of Openshift content
    - [Official Openshift Client Binaries Repository](https://mirror.openshift.com/pub/openshift-v4/clients/ocp/latest/)
    - NOTE: While you can download the `openshift-install` binary from here, historically it has been found that the repo-provided executable and the "proper" executable which is supposed to be extracted from the Quay images are different. Whenever possible, please source your installer executable from the images using `oc`.
* `openshift-install` binary which is extracted from the mirrored blobs produced by `oc` using an adequate Red Hat Cluster Manager pull secret.
    - NOTE: There is a direct relationship between this executable and the OCP release images.  If you use the wrong openshift-install executable it will lead to an unsuccessful deployment of OpenShift.
* `kubectl` binary which is co-sourced within the appropriate `oc` binary tarball for toolchain and client access use cases


<br />

A typical bundle generated with this toolset will appear like so:

```
➜  bundle tree -L 2
.
├── bin
│   ├── bundle-manifest.yaml
│   ├── community-operator-images.yaml
│   ├── image-config.yaml
│   ├── kubectl
│   ├── oc
│   ├── oc-mirror
│   ├── openshift-install
│   └── redhat-operator-images.yaml
├── cloud-dependencies
│   ├── awscli-exe-linux-x86_64.zip
│   ├── aws-vmimport-policy.json
│   └── aws-vmimport-role.json
├── containers
│   ├── mirror-registry.tar.gz
│   ├── nginx.tar
│   └── registry.tar
├── openshift-release-dev
│   └── oc-mirror-workspace
│       └── src
│           ├── charts
│           ├── publish
│           ├── release-signatures
│           └── v2
├── operators
│   ├── community
│   │   ├── mirror_seq1_000000.tar
│   │   ├── oc-mirror-workspace
│   │   └── publish
│   └── redhat
│       ├── mirror_seq1_000000.tar
│       ├── mirror_seq1_000001.tar
│       ├── mirror_seq1_000002.tar
│       ├── mirror_seq1_000003.tar
│       ├── oc-mirror-workspace
│       └── publish
└── rhcos-aws.x86_64.vmdk.gz

18 directories, 20 files
```
<br />

This project/tool does not assume a specific structure, if you so desire, you can leverage the individual Ansible roles in your own projects and create your own generation playbook(s). Please see each role's README.md for role-specific documentation.

Self-extracting Bundle files created
--------------
Self-extracting files created for a particular OpenShift version.

```
.
├── ocp-4.11.34-binaries-installer.run
├── ocp-cloudcli-installer.run
├── ocp-community-operators-installer-0.run
├── ocp-containers-installer.run
├── ocp-redhat-operators-installer-0.run
├── ocp-redhat-operators-installer-1.run
├── ocp-redhat-operators-installer-2.run
└── ocp-redhat-operators-installer-3.run
```

Ansible Roles Included
--------------

* `cloud-dependencies` is the Ansible role that provides the cloud-dependencies folder, with the cloud CLI binaries and tertiary template materials as needed.
* `openshift-content-mirror` is the Ansible role that provides the core Openshift 4 mirror via the `openshift-release-dev` folder seen in this bundle example, which is 1 for 1 what is pulled directly from Quay and the Red Hat Registry when using `oc-mirror` per the product documentation.
* `rhcos-image-download` is the Ansible role that provide the appropriate RHCOS image depending on the cloud target selected. This is used to simplify/translate a simple input parameter such as `rhv, metal, aws, azure, ...` into its appropriate download link, as well as checksum validate the image file.
* `create-ocp-bundles` this is the Ansible role that creates self extracting bundles.
* `redhat_operators`, `community-operators`, and `certified-operators` mirror the selected operator catalogs with oc-mirror.
