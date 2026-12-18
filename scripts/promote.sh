#!/usr/bin/env bash
set -euo pipefail
v=${1:?Supply a release version}
[[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
source_image="localhost:8081/docker/kibuzzz/pipeline-lab:$v"
stage="localhost:8081/docker-staging-local/pipeline-lab:$v"
release="localhost:8081/docker-release-local/pipeline-lab:$v"
docker pull -q --platform linux/amd64 "$source_image"
docker tag "$source_image" "$stage"
docker push -q "$stage"
docker pull -q --platform linux/amd64 "$stage"
docker run --rm --platform linux/amd64 "$stage" python -c '
import sys
from app import app
with app.test_client() as client:
    health = client.get("/health")
    index = client.get("/")
    print(health.json, index.json)
    assert health.status_code == 200 and health.json == {"status": "ok"}
    assert index.status_code == 200 and index.json["version"] == sys.argv[1]
' "$v"
jf rt docker-promote pipeline-lab docker-staging-local docker-release-local \
  --source-tag="$v" --target-tag="$v" --copy=true
jf rt s "docker-release-local/pipeline-lab/$v/*" --include="path" | jq -r '.[].path'
docker pull -q --platform linux/amd64 "$release"
for image in "$source_image" "$stage" "$release"; do
  id=$(docker image inspect --format '{{.Id}}' "$image")
  echo "$image $id"
  [[ $id == "$(docker image inspect --format '{{.Id}}' "$source_image")" ]]
done
