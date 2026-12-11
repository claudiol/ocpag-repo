# Operations guide

This is the runbook for the mirror registry on `mirror-registry-ntv2f.eastus.cloudapp.azure.com`. Dev is the only organization filled from the internet. QA and Prod receive a later push of the same disk bundle, so the digests match and those environments can lag behind Dev.

Run `scripts/install-mirror-registry.sh` on the VM, not inside the ocpag container. The other playbooks can run through `container/ocpag.sh` on a machine that is not RHEL 9.

## Registry setup

Generate the initial Quay password and save the printed value. The install script does not print it again. `openssl rand -hex 8` is a 16-character password. The installer uses it for the user `init` unless `MIRROR_REGISTRY_USER` is set.

```bash
export MIRROR_REGISTRY_PASSWORD=$(openssl rand -hex 8)
echo "$MIRROR_REGISTRY_PASSWORD"
scripts/install-mirror-registry.sh
```

Create the organizations, then one push robot in each organization. Quay returns a robot token only when the robot is created. The script writes the auth files and does not print the token.

```bash
export MIRROR_REGISTRY_PASSWORD='the-init-user-password'
scripts/create-quay-organizations.sh
scripts/create-quay-robots.sh
```

| Organization | Robot | Auth file | Who pulls from it |
|---|---|---|---|
| `ops_dev` | `ops_dev+mirror` | `$HOME/.quay-ops_dev.json` | Development clusters |
| `ops_qa` | `ops_qa+mirror` | `$HOME/.quay-ops_qa.json` | QA clusters |
| `ops_prod` | `ops_prod+mirror` | `$HOME/.quay-ops_prod.json` | Production clusters |

An auth file holds one login per registry host. All three organizations are on `mirror-registry-ntv2f.eastus.cloudapp.azure.com:8443`, so the robots cannot share `~/.docker/config.json` or `$XDG_RUNTIME_DIR/containers/auth.json`.

If the robots already exist, set `MIRROR_REGISTRY_ROBOT` to the short name and run `scripts/create-quay-authfiles.sh`. It prompts for each saved token. `scripts/create-quay-robots.sh --regenerate` replaces a token and rewrites the auth file. The previous token stops working.

Leave `oc_mirror_config.authfile` set to the OpenShift pull secret. That file authorizes the download from `quay.io` and `registry.redhat.io`. Pass the robot file only to `scripts/mirror-to-registry.sh` with `--authfile`. `--prefix` must be the organization that robot belongs to.

## Disk layout and the shared cache

Each z-stream gets its own destination directory. The oc-mirror blob cache is shared. The cache is not tied to one release. A later mirror reuses blobs already stored there and downloads only the blobs the new release adds.

| Release | Variables file | Destination | Cache |
|---|---|---|---|
| 4.22.24 | `ocp4_22_variables.yml` | `/home/azureuser/images` | `/home/azureuser/oc-mirror-cache` |
| 4.22.25 | `ocp4_22_25_variables.yml` | `/home/azureuser/images-4.22.25` | `/home/azureuser/oc-mirror-cache` |
| 4.22.26 | `ocp4_22_26_variables.yml` | `/home/azureuser/images-4.22.26` | `/home/azureuser/oc-mirror-cache` |

`ocp4_22_variables.yml` currently sets `cache_dir` to `/home/azureuser/images/cache`. That directory is inside the 4.22.24 bundle. Move it to `/home/azureuser/oc-mirror-cache` before deleting `/home/azureuser/images`, then point every variables file at the new path. Deleting the 4.22.24 bundle directory while the cache still lives inside it deletes the cache.

A new destination still receives a complete archive for that release. oc-mirror builds the archive from the shared cache plus the new blobs. The network transfer is the delta. The archive on disk is the full payload for that z-stream.

Do not run a second mirror into a destination you still need to promote. oc-mirror deletes the previous `mirror_*.tar` files in that directory before writing the new archive.

`scripts/check-variables.py` checks a variables file before a mirror. It reports an additional image with neither a tag nor a digest, a marketplace index for 4.22 or newer, an authfile or pull secret that is not an absolute path, a cache directory that is the same as the bundle directory, and an operator entry with a missing name or a padded channel.

One oc-mirror process may use the shared cache at a time. `scripts/with-mirror-lock.sh` reads `oc_mirror_config.cache_dir` from the variables file and holds `<cache_dir>/oc-mirror.lock` until the command exits. A second job waits. Wrap every `generate*.yml` playbook and every `scripts/mirror-to-registry.sh` run. Disk-to-mirror uses the cache too.

```bash
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  ansible-playbook generate.yml -e @ocp4_22_variables.yml
```

## First mirror

Check the variables file, then download to disk. `generate.yml` writes the release payload under `<destination>/openshift-release-dev`. The operator playbooks write `<destination>/operators/redhat`, `operators/community`, and `operators/certified`.

With `openshift_full_channel: false` and empty `openshift_min_version` and `openshift_max_version`, the release image set is `stable-4.22` bounded to `desired_ocp_version`. That is the full payload of that one release. `openshift_graph: true` includes the update graph. It does not mirror every z-stream in the channel.

`operator_full_catalogs` is `false` for all three catalogs. oc-mirror receives only the package names in `desired_redhat_operators` and `desired_community_operators`. An empty `desired_certified_operators` mirrors no certified packages. Additional images, including a catalog index listed there, are still copied. The v2 templates send each package `name` and do not send `channel`. A later run of an operator playbook resolves those packages at the current channel head.

```bash
scripts/check-variables.py ocp4_22_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  ansible-playbook generate.yml -e @ocp4_22_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  ansible-playbook generate-rh-operators.yml -e @ocp4_22_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  ansible-playbook generate-community-operators.yml -e @ocp4_22_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  ansible-playbook generate-certified-operators.yml -e @ocp4_22_variables.yml
```

Back up the destination directory after these playbooks succeed and before you delete it. The backup is the `mirror_*.tar` archives and each `working-dir`. Leave the shared cache out of that copy. Restoring the backup on another disk lets `scripts/mirror-to-registry.sh --bundle` promote the same bits without the original VM directory.

Push that disk bundle to Dev only:

```bash
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_dev.json" --prefix ops_dev
```

Images land in these repositories:

| Disk directory | Registry repository |
|---|---|
| `openshift-release-dev` | `ops_dev/release` |
| `operators/redhat` | `ops_dev/rh_operators` |
| `operators/community` | `ops_dev/community_operators` |
| `operators/certified` | `ops_dev/certified_operators` |

The release push uses `--parallel-images` and `--parallel-layers` from the variables file (default 1). Operator catalogs are not throttled. `--only release` pushes only the release repository. `--only redhat,community,certified` pushes only the operator repositories. Catalogs missing from the bundle are skipped.

## Promotion

Do not run the generate playbooks again for a promotion. Keep the disk directory until Prod has that same bundle. Push it to the next organization with that organization's robot.

```bash
scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_qa.json" --prefix ops_qa

scripts/with-mirror-lock.sh --vars ocp4_22_variables.yml -- \
  scripts/mirror-to-registry.sh --vars ocp4_22_variables.yml \
  --authfile "$HOME/.quay-ops_prod.json" --prefix ops_prod
```

QA and Prod use the same repository names under their own organization. They stay on the previous bundle until that push.

A z-stream upgrade and an operator update do not have to move together.

To promote a new OpenShift payload, change `desired_ocp_version` and `ocp_version` in a new variables file, run only `generate.yml`, and push with `--only release`. The operator repositories already in QA or Prod stay as they are. Images from the previous z-stream remain in the registry. The new push adds the new payload.

To promote operators, push the operator disk directories with `--only redhat,community,certified`. The pruned set is the package list from the playbook that built that disk directory. A push cannot select one package out of a catalog archive. Leave that disk directory in place when QA and Prod should receive the set already downloaded. Run the operator playbooks again only when you want the current channel heads.

## A new z-stream

Copy the current variables file. For 4.22.25, copy `ocp4_22_variables.yml` to `ocp4_22_25_variables.yml` and change:

* `desired_ocp_version` and `ocp_version` to `4.22.25`
* `destination` to `/home/azureuser/images-4.22.25`
* `oc_mirror_config.cache_dir` to the shared cache, `/home/azureuser/oc-mirror-cache`
* `bundle_destination_dir` to `/home/azureuser/bundles-4.22.25`

Leave `olm_catalog_version` at `4.22`. Leave `openshift_full_channel` false and the min and max versions empty. Copy the operator package lists unchanged unless the operator set is meant to change.

```bash
scripts/check-variables.py ocp4_22_25_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_25_variables.yml -- \
  ansible-playbook generate.yml -e @ocp4_22_25_variables.yml
scripts/with-mirror-lock.sh --vars ocp4_22_25_variables.yml -- \
  scripts/mirror-to-registry.sh --vars ocp4_22_25_variables.yml \
  --authfile "$HOME/.quay-ops_dev.json" --prefix ops_dev --only release
```

Keep using `ocp4_22_variables.yml` and `/home/azureuser/images` to promote 4.22.24 until that bundle has reached Prod. The same steps apply to 4.22.26: a new destination directory, the same shared cache, and a variables file that still names `4.22` for the operator catalogs.

## Verify the cluster

oc-mirror writes the cluster manifests during the disk-to-mirror push. They describe the registry and organization from that push. Apply the Dev files only to a development cluster. After a push to `ops_qa` or `ops_prod`, apply the files written by that push.

Release manifests:

```text
<destination>/openshift-release-dev/working-dir/cluster-resources/
```

Operator manifests, one directory per catalog that was pushed:

```text
<destination>/operators/redhat/working-dir/cluster-resources/
<destination>/operators/community/working-dir/cluster-resources/
<destination>/operators/certified/working-dir/cluster-resources/
```

A release-only push writes `idms-oc-mirror.yaml`, `itms-oc-mirror.yaml`, `signature-configmap.yaml`, and `updateService.yaml`. It does not write a CatalogSource. An operator push writes the CatalogSource and ClusterCatalog files for that catalog.

Before applying, confirm every mirror in `idms-oc-mirror.yaml` uses this registry and the organization you just pushed. Then apply that directory:

```bash
oc apply -f <destination>/openshift-release-dev/working-dir/cluster-resources/
oc apply -f <destination>/operators/redhat/working-dir/cluster-resources/
oc apply -f <destination>/operators/community/working-dir/cluster-resources/
oc apply -f <destination>/operators/certified/working-dir/cluster-resources/
oc get imagedigestmirrorset,imagetagmirrorset
oc get catalogsource -n openshift-marketplace
oc get pods -n openshift-marketplace
```

The CatalogSource pods for the catalogs you pushed should be `Running`. The image in each CatalogSource should be the index in that cluster's organization, not `registry.redhat.io` and not another environment's organization. `oc adm upgrade` should list the mirrored release. A channel head you did not put in the variables file should not appear as a new catalog package.
