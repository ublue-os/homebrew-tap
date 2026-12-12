class Gnomad < Formula
  desc "TUI for managing tinted color schemes and wallpapers in GNOME"
  homepage "https://github.com/GooseRooster/gnomad"
  url "https://github.com/GooseRooster/gnomad/archive/refs/tags/v0.6.1.tar.gz"
  sha256 "8db971c83096f667a953888e952230658caf8bbf74b644a52cf7a211ada5c52f"
  license "GPL-3.0-or-later"

  livecheck do
    url "https://github.com/GooseRooster/gnomad/releases"
    strategy :github_releases
  end

  depends_on linux: :any
  depends_on "rust" => :build
  depends_on "gowall"
  depends_on "ublue-os/tap/tinty"

  def install
    system "cargo", "install", *std_cargo_args
  end

  def caveats
    <<~EOS
      gnomad needs `git` in PATH on first run to clone the
      tinted-theming schemes repo, and a GNOME 45+ Wayland session.
      Wallpaper features are opt-in: set `wallpaper_enabled = true`
      in ~/.config/gnomad/config.toml to enable them.
    EOS
  end

  test do
    assert_match "gnomad #{version}", shell_output("#{bin}/gnomad --version")
  end
end
