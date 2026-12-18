#!/bin/bash

# Check for unpinned dependencies in pyproject.toml, Dockerfiles and
# Docker Compose files.
set -euo pipefail

check_pyproject_toml() {
  local filename="$1"

  if [[ ! -f "$filename" ]]; then
    echo "ERROR: File not found: $filename"
    return 1
  fi

  local unpinned_deps=()
  local in_dependencies=false
  local in_dev_dependencies=false
  local bracket_count=0

  while IFS= read -r line; do
    if [[ "$line" =~ ^dependencies[[:space:]]*=[[:space:]]*\[ ]]; then
      in_dependencies=true
      bracket_count=1
      continue
    fi

    if [[ "$line" =~ ^dev[[:space:]]*=[[:space:]]*\[ ]]; then
      in_dev_dependencies=true
      bracket_count=1
      continue
    fi

    if [[ "$in_dependencies" == true ]] || [[ "$in_dev_dependencies" == true ]]; then
      [[ "$line" =~ \[ ]] && ((bracket_count++)) || true
      [[ "$line" =~ \] ]] && ((bracket_count--)) || true

      if [[ $bracket_count -eq 0 ]]; then
        in_dependencies=false
        in_dev_dependencies=false
        continue
      fi

      if [[ "$line" =~ \"([^\"]+)\" ]]; then
        local dep="${BASH_REMATCH[1]}"
        if [[ ! "$dep" =~ == ]]; then
          unpinned_deps+=("$dep")
        fi
      fi
    fi
  done < "$filename"

  if [[ ${#unpinned_deps[@]} -gt 0 ]]; then
    echo "ERROR: Unpinned dependencies found in $filename:"
    printf '%s\n' "${unpinned_deps[@]}"
    return 1
  fi

  return 0
}

# FROM lines must name an image literally (no ARG) with an exact tag that is
# not "latest". FROM scratch and FROM <earlier stage> are allowed.
check_dockerfile() {
  local filename="$1"
  local stages=()
  local errors=()

  while IFS= read -r line; do
    if [[ ! "$line" =~ ^[[:space:]]*[Ff][Rr][Oo][Mm][[:space:]]+ ]]; then
      continue
    fi

    # Drop the FROM keyword and any --platform style flags
    local rest
    rest=$(echo "$line" | sed -E 's/^[[:space:]]*[Ff][Rr][Oo][Mm][[:space:]]+//; s/--[a-z]+=[^[:space:]]+[[:space:]]+//g')
    local image stage
    image=$(echo "$rest" | awk '{print $1}')
    stage=$(echo "$rest" | awk 'tolower($2) == "as" {print $3}')

    if [[ "$image" == *'${'* || "$image" == *'$'* ]]; then
      errors+=("$line (image built from ARG)")
    elif [[ "$image" == "scratch" ]] || [[ " ${stages[*]-} " == *" $image "* ]]; then
      :
    else
      local without_digest="${image%%@*}"
      local last_part="${without_digest##*/}"
      if [[ "$last_part" != *:* ]]; then
        errors+=("$line (no tag)")
      elif [[ "${last_part##*:}" == "latest" ]]; then
        errors+=("$line (uses latest)")
      fi
    fi

    [[ -n "$stage" ]] && stages+=("$stage")
  done < "$filename"

  if [[ ${#errors[@]} -gt 0 ]]; then
    echo "ERROR: Unpinned base images found in $filename:"
    printf '%s\n' "${errors[@]}"
    return 1
  fi

  return 0
}

# Compose images must be pinned as image:tag@sha256:<digest>
check_compose_file() {
  local filename="$1"
  local errors=()

  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*image:[[:space:]]*[\"\']?([^\"\'[:space:]#]+) ]]; then
      local image="${BASH_REMATCH[1]}"
      if [[ ! "$image" =~ :[^@/]+@sha256:[0-9a-f]{64}$ ]]; then
        errors+=("$image")
      fi
    fi
  done < "$filename"

  if [[ ${#errors[@]} -gt 0 ]]; then
    echo "ERROR: Compose images not pinned as image:tag@sha256:<digest> in $filename:"
    printf '%s\n' "${errors[@]}"
    return 1
  fi

  return 0
}

status=0

check_pyproject_toml "pyproject.toml" || status=1

while IFS= read -r -d '' file; do
  check_dockerfile "$file" || status=1
done < <(find . -path ./.git -prune -o -path ./.venv -prune -o -path ./node_modules -prune -o \
  -type f \( -name 'Dockerfile' -o -name 'Dockerfile.*' -o -name '*.Dockerfile' \) -print0)

while IFS= read -r -d '' file; do
  check_compose_file "$file" || status=1
done < <(find . -path ./.git -prune -o -path ./.venv -prune -o -path ./node_modules -prune -o \
  -type f \( -name 'compose.yaml' -o -name 'compose.yml' -o -name 'compose.*.yaml' -o -name 'compose.*.yml' \
  -o -name 'docker-compose*.yaml' -o -name 'docker-compose*.yml' \) -print0)

if [[ $status -ne 0 ]]; then
  exit 1
fi

echo "All dependencies are properly pinned."
exit 0
