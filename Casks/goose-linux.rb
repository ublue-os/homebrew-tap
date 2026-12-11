cask "goose-linux" do
  version "1.63.0"
  sha256 "bcb706d69423adb103ea03c26385c1a5e7709d872e93beb4177a3e096c7cb575"

  url "https://github.com/aaif-goose/goose/releases/download/v#{version}/Goose-#{version}-1.x86_64.rpm"
  name "Goose"
  desc "Open source, extensible AI agent that goes beyond code suggestions"
  homepage "https://goose-docs.ai/"

  livecheck do
    url "https://github.com/aaif-goose/goose/releases"
    regex(%r{/v?(\d+(?:\.\d+)+)/Goose[._-]v?\d+(?:\.\d+)+-\d+\.x86_64\.rpm}i)
    strategy :github_releases do |json, regex|
      json.map do |release|
        next if release["draft"] || release["prerelease"]

        release["assets"]&.map do |asset|
          match = asset["browser_download_url"]&.match(regex)
          next if match.blank?

          match[1]
        end
      end.flatten
    end
  end

  depends_on formula: "cpio"
  depends_on formula: "rpm2cpio"

  binary "usr/lib/Goose/Goose", target: "goose-desktop"
  artifact "Goose.desktop",
           target: "#{Dir.home}/.local/share/applications/Goose.desktop"
  artifact "usr/share/pixmaps/Goose.png",
           target: "#{Dir.home}/.local/share/icons/Goose.png"

  preflight_steps do
    run "/bin/sh",
        args:  ["-c",
                "'{{HOMEBREW_PREFIX}}/bin/rpm2cpio' '{{staged_path}}/Goose-#{version}-1.x86_64.rpm' | " \
                "'{{HOMEBREW_PREFIX}}/bin/cpio' -idm --quiet"],
        chdir: "."

    mkdir_p ".local/share/applications", base: :home
    mkdir_p ".local/share/icons", base: :home

    write_file "Goose.desktop", <<~EOS
      [Desktop Entry]
      Name=Goose
      Comment=Open source, extensible AI agent that goes beyond code suggestions
      Exec={{HOMEBREW_PREFIX}}/bin/goose-desktop %U
      Icon=Goose
      Terminal=false
      Type=Application
      Categories=Development;
      MimeType=x-scheme-handler/goose;
      StartupWMClass=goose
    EOS
  end

  zap trash: [
    "~/.config/Goose",
    "~/.local/share/Goose",
  ]
end
