#!/bin/bash

set -euo pipefail

DEVELOPER_ID_COUNT="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | grep -c 'Developer ID Application' || true)"
DEVELOPMENT_COUNT="$({ security find-identity -v -p codesigning 2>/dev/null || true; } | grep -c 'Apple Development' || true)"

[[ "$DEVELOPER_ID_COUNT" -gt 0 ]] && echo "Developer ID Application certificate: available" || echo "Developer ID Application certificate: missing"
[[ "$DEVELOPMENT_COUNT" -gt 0 ]] && echo "Apple Development certificate: available" || echo "Apple Development certificate: missing"

if [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
  echo "Notarization credentials: App Store Connect API key available"
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
  echo "Notarization credentials: Apple ID credentials available"
else
  echo "Notarization credentials: missing"
fi

if [[ "$DEVELOPER_ID_COUNT" -gt 0 ]] && {
  [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]] ||
    [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]];
}; then
  echo "Release signing status: ready"
else
  echo "Release signing status: not ready"
fi
