# Release metadata is prepared and checked by release_manifest.py.
# Human publishing/setup steps: packaging/README.md.
cask "night-conductor" do
  version "1.2.0"
  sha256 "f2a3e0b46933766f8a80d2b6962d61166025887a78728a3f001311689d200676"

  url "https://github.com/jkkorn/Night-Conductor/releases/download/v#{version}/Night-Conductor-#{version}.zip"
  name "Night Conductor"
  desc "Weekly AI usage at a glance, and a planner for your weekly reset"
  homepage "https://github.com/jkkorn/Night-Conductor"

  depends_on macos: ">= :sequoia"
  app "Night Conductor.app"

  caveats <<~EOS
    The prebuilt app is not notarized yet, so macOS blocks the first launch.
    Either install with:
      brew install --cask --no-quarantine jkkorn/tap/night-conductor
    or clear the quarantine once:
      xattr -dr com.apple.quarantine "/Applications/Night Conductor.app"
  EOS

  zap trash: [
    "~/Library/Preferences/app.night-conductor.plist",
    "~/Library/Application Support/Night Conductor",
    "~/Library/LaunchAgents/com.autoconduct.agent.plist",
  ]
end
