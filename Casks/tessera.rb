cask "tessera" do
  version "0.5.0"
  sha256 "a5a2318a85cfbbd720a3404ba8d4fc1e461ec8f1cb29c52bd59cb6666cae24d6"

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
  binary "#{appdir}/Tessera.app/Contents/Resources/tessera-install"
  binary "#{appdir}/Tessera.app/Contents/Resources/tessera-uninstall"

  uninstall quit: "com.spidey.tessera"

  caveats <<~EOS
    1. Open Tessera from /Applications. This release is not notarized, so macOS
       blocks it: go to System Settings → Privacy & Security, scroll down, click
       "Open Anyway", then open it again.

    2. Set up the login items:
         tessera-install --app #{appdir}/Tessera.app

    Before `brew uninstall`, remove the login items with tessera-uninstall.
  EOS
end
