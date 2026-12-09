# Source-of-truth Homebrew cask for Rydlouka. scripts/release.sh seeds this into
# shchahrykovich/homebrew-apps (Casks/rydlouka.rb) on first publish and rewrites the
# version + sha256 lines on every release.
cask "rydlouka" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/shchahrykovich/rydlouka/releases/download/v#{version}/rydlouka-#{version}.dmg"
  name "Rydlouka"
  desc "Terminal on libghostty with a workspace/session sidebar and a full control API"
  homepage "https://github.com/shchahrykovich/rydlouka"

  # Sparkle updates the app in place; brew upgrade acts only when the installed bundle is older than the tap
  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Rydlouka.app"
  # not `agtermctl`: the agterm cask links that name, and the two would refuse each other
  binary "#{appdir}/Rydlouka.app/Contents/MacOS/agtermctl", target: "rydloukactl"

  # The app is Developer ID signed, notarized and stapled. Gatekeeper still asks to confirm the first launch while
  # Homebrew's quarantine attribute is on the bundle, so it is removed from the staged copy, before the move to
  # /Applications. A failure only costs that question, so it warns.
  preflight_steps do
    run "/bin/sh",
        args: [
          "-c",
          'err=$(/usr/bin/xattr -dr com.apple.quarantine "$1" 2>&1 >/dev/null) || ' \
          'echo "Warning: could not remove quarantine from $1 ($(printf "%s\n" "$err" | head -n 1)); ' \
          'macOS may ask to confirm the first launch" >&2',
          "sh",
          "{{staged_path}}/Rydlouka.app",
        ]
  end

  # ~/.config/agterm is left: an installed agterm reads the same keymap, hooks and ghostty.conf.
  zap trash: [
    "~/Library/Application Support/rydlouka",
    "~/Library/Caches/com.shchahrykovich.rydlouka",
    "~/Library/Preferences/com.shchahrykovich.rydlouka.plist",
    "~/Library/Saved Application State/com.shchahrykovich.rydlouka.savedState",
  ]
end
