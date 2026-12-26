class Tessera < Formula
  desc "BSP tiling window manager for macOS"
  homepage "https://github.com/Spidey03/tessera"
  url "https://github.com/Spidey03/tessera/releases/download/v0.4.1/tessera-0.4.1.tar.gz"
  version "0.4.1"
  sha256 "8797c5e6e504f412b41ca691e5b2cec1ac44fbe5ad13076333ac1767ebc2734c"
  license "MIT"

  depends_on macos: :sonoma

  # NOTE: do NOT run `brew services start tessera`. macOS 15+ denies
  # Accessibility/Input Monitoring to launchd-spawned (unsigned) processes, so
  # the daemon is started THROUGH Terminal.app instead. Run `tessera-install`
  # once to wire up the login items.
  def install
    # Build release binaries and assemble Tessera.app into the staging dir.
    # --disable-sandbox: without it SwiftPM's nested manifest sandbox fails
    # inside Homebrew's build sandbox (sandbox-exec: Operation not permitted).
    ENV["TESSERA_DEST"] = "#{buildpath}/Tessera.app"
    ENV["SWIFT_BUILD_FLAGS"] = "--disable-sandbox"
    system "./scripts/build_app.sh"

    libexec.install "Tessera.app"
    bin.install "TesseraKit/.build/release/TesseraDaemon" => "tessera"
    bin.install "scripts/tessera-install.sh" => "tessera-install"
    bin.install "scripts/tessera-uninstall.sh" => "tessera-uninstall"
  end

  def caveats
    <<~EOS
      Wire up the login items (menu bar app + tiling daemon) once:

      brew services is NOT used here: on macOS 15+ a launchd-spawned process is
      denied Accessibility / Input Monitoring grants. Tessera starts the daemon
      through Terminal.app so it inherits your terminal's grants.

        1. System Settings → Privacy & Security → Accessibility and
           Input Monitoring: add your terminal (Terminal.app, etc.).
        2. Run:  tessera-install
        3. Check: tessera-install --check

      A Terminal window appears briefly at each login — that is the daemon
      being launched inside your granted terminal.

      Remove anytime with:  tessera-uninstall
      (keeps ~/.config/tessera; add --purge to remove it too)
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/tessera --version")
  end
end
