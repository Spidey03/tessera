cask "tessera" do
  version "0.4.1"
  sha256 "fa18f89e8171ff0a5cc2c71f061842a37822ea7a2c16c3fd9d874e5041adbf13"

  url "https://github.com/Spidey03/tessera/releases/download/v#{version}/tessera-#{version}.dmg"
  name "Tessera"
  desc "BSP tiling window manager (menu bar app + daemon)"
  homepage "https://github.com/Spidey03/tessera"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on :macos

  app "Tessera.app"

  # 0.4.1 does not bundle these scripts. Drop the condition with the next release.
  if version != "0.4.1"
    binary "#{appdir}/Tessera.app/Contents/Resources/tessera-install"
    binary "#{appdir}/Tessera.app/Contents/Resources/tessera-uninstall"
  end

  installer = if version == "0.4.1"
    "bash <(curl -fsSL https://raw.githubusercontent.com/Spidey03/tessera/v0.4.1/scripts/tessera-install.sh)"
  else
    "tessera-install"
  end

  uninstall quit: "com.spidey.tessera"

  caveats <<~EOS
    1. Open Tessera from /Applications. This release is not notarized, so macOS
       blocks it: go to System Settings → Privacy & Security, scroll down, click
       "Open Anyway", then open it again.

    2. Set up the login items:
         #{installer} --app #{appdir}/Tessera.app

    Before `brew uninstall`, remove the login items with tessera-uninstall
    (in 0.4.1, turn off "Start at Login" in the menu instead).
  EOS
end
