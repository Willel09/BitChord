#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
if git grep -nE 'LyricsAudioAligner|SpeechTranscriber|SFSpeechRecognizer|NSSpeechRecognitionUsageDescription' -- AppleApp/Sources AppleApp/project.yml; then
  echo "Unexpected on-device speech recognition" >&2
  exit 1
fi
grep -q 'LyricsBridge.shared.fetchWithSourceStates' AppleApp/Sources/PlaybackSession/PlaybackController+Lyrics.swift
echo "Provider lyrics enabled; no local speech recognition"
