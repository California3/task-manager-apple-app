#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 ClientTests/test_chat_host_latency.py
python3 ClientTests/test_plain_wire.py
compiler="${SWIFTC:-swiftc}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$compiler" -frontend -parse -enable-bare-slash-regex TaskManager/*.swift WorkspaceUITests/*.swift
args=(-warnings-as-errors -enable-bare-slash-regex)
route_sources=()
if [[ "$(uname -s)" == Linux ]]; then
  args+=(-use-ld=bfd)
else
  route_sources=(TaskManager/ServerRoute.swift TaskManager/ProxyTLSFramer.swift)
fi
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  ClientTests/SessionRequests.swift -o "$work/check-client"
"$work/check-client"
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  TaskManager/NativeUpdatesView.swift TaskManager/NativeUpdateCatalog.swift ClientTests/NativeUpdateCatalogRequests.swift -o "$work/check-update-catalog"
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  TaskManager/NativeWorkspaceSettingsView.swift TaskManager/NativeUpdatesView.swift TaskManager/NativeUpdateCatalog.swift ClientTests/NativeSettingsUpdatesRequests.swift -o "$work/check-admin-settings"
"$work/check-admin-settings"
"$work/check-update-catalog"
"$compiler" "${args[@]}" TaskManager/TaskTranscriptCard.swift ClientTests/TranscriptCards.swift -o "$work/check-transcript-cards"
"$work/check-transcript-cards"
"$compiler" "${args[@]}" TaskManager/AskUserQuestionCard.swift TaskManager/RunnerQuestionCard.swift ClientTests/AskUserQuestion.swift -o "$work/check-agent-question"
"$work/check-agent-question"
if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" "${args[@]}" TaskManager/ChatMarkdown.swift ClientTests/MarkdownCheck.swift -o "$work/check-markdown"
  "$work/check-markdown"
fi

"$compiler" "${args[@]}" TaskManager/ScopedPluginRoute.swift ClientTests/ScopedPluginRouteCheck.swift -o "$work/check-plugin-route"
"$work/check-plugin-route"
