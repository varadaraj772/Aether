cask "aether" do
  version "1.0.0"
  sha256 "f979c1693c57dbcb87f1d7f2856c5fdb15b3b171370fd2ccd7948f3773860496"

  url "https://github.com/varadaraj772/Aether/releases/download/v#{version}/Aether-Apple-Native.dmg"
  name "Aether"
  desc "Private, local-first semantic and multimodal file search"
  homepage "https://aether.varada.me/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :tahoe

  app "Aether.app"

  zap trash: [
    "~/.aether",
    "~/Library/Preferences/com.Aether.plist",
    "~/Library/Saved Application State/com.Aether.savedState",
  ]

  caveats <<~EOS
    Aether is currently ad-hoc signed (not notarized). If macOS Gatekeeper blocks launch:
      xattr -cr /Applications/Aether.app
    or reinstall with:
      brew install --cask --no-quarantine varadaraj772/aether/aether
  EOS
end
