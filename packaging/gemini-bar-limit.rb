# typed: strict
# frozen_string_literal: true

cask "gemini-bar-limit" do
  version "0.1.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/filiptepper/gemini-bar-limit/releases/download/v#{version}/GeminiBarLimit-#{version}-macOS.zip"
  name "GeminiBarLimit"
  desc "Menu-bar display of Gemini and Antigravity usage limits (unofficial)"
  homepage "https://github.com/filiptepper/gemini-bar-limit"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :ventura"

  app "GeminiBarLimit.app"

  zap trash: "~/Library/Preferences/dev.local.geminibarlimit.plist"

  caveats <<~EOS
    GeminiBarLimit is not notarized by Apple. On first launch macOS may block it:
    open System Settings > Privacy & Security and choose "Open Anyway".
    It requires Antigravity CLI (`agy`) to be installed and signed in.
  EOS
end
