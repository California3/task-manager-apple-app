#!/usr/bin/env bash
# Isolated HTTP interceptors only; no real server, credentials or simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
compiler="${SWIFTC:-swiftc}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
args=(-warnings-as-errors -enable-bare-slash-regex)
route_sources=()
if [[ "$(uname -s)" == Linux ]]; then
  args+=(-use-ld=bfd)
else
  route_sources=(TaskManager/ServerRoute.swift TaskManager/ProxyTLSFramer.swift)
fi
"$compiler" "${args[@]}" TaskManager/{Conversation,ChatToolRecord,ChatArtifactReference,SessionInsight,TaskTranscriptCard,SessionPins,SlashCompletion,ChatAttachment,TaskManagerAPI,NotebookMarkdownEdit,NativeGlobalFilesAPI,RunnerQuestionCard,PlainTextTransport,ConversationGroupManagement}.swift "${route_sources[@]}" ClientTests/GroupManagementCheck.swift -o "$work/check-group-management"
"$work/check-group-management"
