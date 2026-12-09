cask "goose-linux" do
  version "1.62.0"
  sha256 "816785d30921e8aa116e4492461f53af9d4e5719e769ffeb6e031c8bb78148e2"

  url "https://github.com/aaif-goose/goose/releases/download/v#{version}/goose-x86_64-unknown-linux-gnu.tar.gz"
  name "Goose"
  desc "Open source, extensible AI agent that goes beyond code suggestions"
  homepage "https://goose-docs.ai/"

  livecheck do
    url "https://github.com/aaif-goose/goose/releases"
    regex(%r{/v?(\d+(?:\.\d+)+)/goose-x86_64-unknown-linux-gnu\.tar\.gz}i)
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

  binary "goose"

  zap trash: [
    "~/.config/Goose",
    "~/.local/share/Goose",
  ]
end
