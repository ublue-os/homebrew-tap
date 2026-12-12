class Tinty < Formula
  desc "Change your terminal, editor and app themes with base16/base24 schemes"
  homepage "https://github.com/tinted-theming/tinty"
  url "https://github.com/tinted-theming/tinty/archive/refs/tags/v0.35.0.tar.gz"
  sha256 "136e13b94ba1a0fbbb7b1aa1e48b70b94ed9f2a45f4abc81937cabe1c819f860"
  license "GPL-3.0-only"

  livecheck do
    url "https://github.com/tinted-theming/tinty/releases"
    strategy :github_releases
  end

  depends_on "rust" => :build

  def install
    system "cargo", "install", *std_cargo_args
  end

  test do
    assert_match "tinty #{version}", shell_output("#{bin}/tinty --version")
  end
end
