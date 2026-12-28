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
  "$compiler" "${args[@]}" TaskManager/PlainTextTransport.swift "${route_sources[@]}" ClientTests/LocalExecutorSocketCheck.swift -o "$work/check-local-executor-socket"
  python3 ClientTests/test_local_executor_socket.py "$work/check-local-executor-socket"
fi
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  ClientTests/SessionRequests.swift -o "$work/check-client"
"$work/check-client"
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" TaskManager/SessionMenuAPI.swift \
  ClientTests/SessionMenuRequests.swift -o "$work/check-session-menu"
"$work/check-session-menu"
"$compiler" "${args[@]}" TaskManager/{Conversation,ChatToolRecord,ChatArtifactReference,SessionInsight,TaskTranscriptCard,SessionPins,SlashCompletion,ChatAttachment,TaskManagerAPI,NotebookMarkdownEdit,NativeGlobalFilesAPI,RunnerQuestionCard,PlainTextTransport,TodoWorkspaceExtras}.swift "${route_sources[@]}" ClientTests/TodoWorkspaceCheck.swift -o "$work/check-todo-workspace"
"$work/check-todo-workspace"
SWIFTC="$compiler" bash scripts/check-group-management.sh

"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" TaskManager/NotebookLiveProtocol.swift TaskManager/NotebookLiveSync.swift \
  ClientTests/NotebookLiveSyncCheck.swift -o "$work/check-notebook-live"
"$work/check-notebook-live"
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  TaskManager/NativeUpdatesView.swift TaskManager/NativeUpdateCatalog.swift ClientTests/NativeUpdateCatalogRequests.swift -o "$work/check-update-catalog"
"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" \
  TaskManager/NativeWorkspaceSettingsView.swift TaskManager/NativeUpdatesView.swift TaskManager/NativeUpdateCatalog.swift ClientTests/NativeSettingsUpdatesRequests.swift -o "$work/check-admin-settings"
"$work/check-admin-settings"
"$work/check-update-catalog"
"$compiler" "${args[@]}" TaskManager/TaskTranscriptCard.swift ClientTests/TranscriptCards.swift -o "$work/check-transcript-cards"
"$compiler" "${args[@]}" TaskManager/WorkspaceNotification.swift ClientTests/NotificationArrivals.swift -o "$work/check-notification-arrivals"
"$work/check-notification-arrivals"
"$work/check-transcript-cards"
"$compiler" "${args[@]}" TaskManager/AskUserQuestionCard.swift TaskManager/RunnerQuestionCard.swift ClientTests/AskUserQuestion.swift -o "$work/check-agent-question"
"$work/check-agent-question"
if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" "${args[@]}" TaskManager/ChatMarkdown.swift ClientTests/MarkdownCheck.swift -o "$work/check-markdown"
  "$work/check-markdown"
fi

"$compiler" "${args[@]}" TaskManager/WorkspaceNotification.swift TaskManager/ScopedPluginRoute.swift ClientTests/ScopedPluginRouteCheck.swift -o "$work/check-plugin-route"

"$compiler" "${args[@]}" TaskManager/Conversation.swift TaskManager/ChatToolRecord.swift TaskManager/ChatArtifactReference.swift TaskManager/SessionInsight.swift TaskManager/TaskTranscriptCard.swift TaskManager/SessionPins.swift TaskManager/SlashCompletion.swift TaskManager/ChatAttachment.swift TaskManager/TaskManagerAPI.swift TaskManager/NotebookMarkdownEdit.swift TaskManager/NativeGlobalFilesAPI.swift TaskManager/RunnerQuestionCard.swift TaskManager/PlainTextTransport.swift "${route_sources[@]}" TaskManager/SentinelProbeAPI.swift ClientTests/SentinelProbeCheck.swift -o "$work/check-sentinel"
"$work/check-sentinel"
"$work/check-plugin-route"

"$compiler" "${args[@]}" TaskManager/BridgeProtocol.swift ClientTests/BridgeProtocolCheck.swift -o "$work/check-bridge-protocol"
"$work/check-bridge-protocol"
if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" "${args[@]}" TaskManager/BridgeProtocol.swift TaskManager/BridgeJournal.swift TaskManager/BridgeFileCipher.swift TaskManager/BridgeCloudStore.swift ClientTests/BridgeCipherCheck.swift -o "$work/check-bridge-cipher"
  "$work/check-bridge-cipher"
fi

"$compiler" "${args[@]}" TaskManager/BridgeProtocol.swift TaskManager/BridgeJournal.swift ClientTests/BridgeJournalCheck.swift -o "$work/check-bridge-journal"
"$work/check-bridge-journal"
"$compiler" "${args[@]}" TaskManager/BridgeProtocol.swift ClientTests/BridgeCatalogCheck.swift -o "$work/check-bridge-catalog"
"$work/check-bridge-catalog"
"$compiler" "${args[@]}" TaskManager/BridgeProtocol.swift ClientTests/BridgeMutationCatalogCheck.swift -o "$work/check-bridge-mutations"
"$work/check-bridge-mutations"

if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" "${args[@]}" TaskManager/{Conversation,ChatToolRecord,ChatArtifactReference,SessionInsight,TaskTranscriptCard,SessionPins,SlashCompletion,ChatAttachment,TaskManagerAPI,NotebookMarkdownEdit,NativeGlobalFilesAPI,RunnerQuestionCard,PlainTextTransport,ServerRoute,ProxyTLSFramer,BridgeProtocol,BridgeJournal,BridgeFileCipher,BridgeCloudStore,BridgeSharedKeychain,BridgeClient,BridgeRouteCoordinator}.swift ClientTests/BridgeRoutingCheck.swift -o "$work/check-bridge-routing"
  "$work/check-bridge-routing"
fi

if [[ "$(uname -s)" == Darwin ]]; then
  "$compiler" "${args[@]}" TaskManager/BridgeFileCipher.swift ClientTests/BridgeFileCipherCheck.swift -o "$work/check-bridge-file"
  "$work/check-bridge-file"
fi
