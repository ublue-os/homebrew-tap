class Pmbootstrap < Formula
  include Language::Python::Virtualenv

  desc "Sophisticated chroot / build / flash tool to develop and install postmarketOS"
  homepage "https://gitlab.postmarketos.org/postmarketOS/pmbootstrap"
  url "https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git", tag: "3.13.1", revision: "1766d7e3661764f159cc9d9dc01f9ea8747582e0"

  license "GPL-3.0-only"

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git do |tags, regex|
      tags.filter_map { |tag| tag[regex, 1] }
    end
  end

  bottle do
    root_url "https://github.com/ublue-os/homebrew-tap/releases/download/pmbootstrap-3.13.1"
    sha256 cellar: :any_skip_relocation, x86_64_linux: "b788be2afb3b20424208ac7ad183522ef72896337e75ef989e74dee6c85a5d9c"
  end

  depends_on linux: :any
  depends_on "python@3.14"

  def install
    virtualenv_install_with_resources
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/pmbootstrap --version")
  end
end
