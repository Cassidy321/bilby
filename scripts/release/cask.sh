#!/usr/bin/env bash

set -euo pipefail

VERSION="${1:?usage: cask.sh <version> <sha256> > bilby.rb}"
SHA256="${2:?usage: cask.sh <version> <sha256> > bilby.rb}"

cat <<CASK
cask "bilby" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/Cassidy321/bilby/releases/download/v#{version}/Bilby-#{version}.dmg"
  name "Bilby"
  desc "Record video calls and transcribe them with the engine you choose"
  homepage "https://github.com/Cassidy321/bilby"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: :sonoma

  app "Bilby.app"
end
CASK
