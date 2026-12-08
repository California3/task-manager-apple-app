#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
compiler="${SWIFTC:-swiftc}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$compiler" -frontend -parse TaskManager/*.swift WorkspaceUITests/*.swift
args=(-warnings-as-errors)
if [[ "$(uname -s)" == Linux ]]; then args+=(-use-ld=bfd); fi
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift \
  ClientTests/SessionRequests.swift -o "$work/check-client"
"$work/check-client"
