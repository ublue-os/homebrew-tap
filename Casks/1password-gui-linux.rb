cask "1password-gui-linux" do
  arch arm: "aarch64", intel: "x86_64"
  arch_suffix =
    case arch
    when "aarch64" then "arm64"
    when "x86_64" then "x64"
    end
  os linux: "linux"

  version "8.12.48"
  sha256 arm:          "e5f637d13990a2d5f2abb755d872d425124f261988401fdd5299be3ad8716d9e",
         intel:        "d4a132eaa1aa1dde6d8137ccbe54f3a779bf53caa73508827e34b889d036c8e2",
         arm64_linux:  "e5f637d13990a2d5f2abb755d872d425124f261988401fdd5299be3ad8716d9e",
         x86_64_linux: "d4a132eaa1aa1dde6d8137ccbe54f3a779bf53caa73508827e34b889d036c8e2"

  url "https://downloads.1password.com/linux/tar/stable/#{arch}/1password-#{version}.#{arch_suffix}.tar.gz"
  name "1Password"
  desc "Password manager that keeps all passwords secure behind one password"
  homepage "https://1password.com/"

  livecheck do
    url "https://releases.1password.com/linux/stable/index.xml"
    regex(/v?(\d+(?:\.\d+)+)/i)
    strategy :xml do |xml, regex|
      xml.get_elements("rss//channel//item//link").map { |item| item.text[regex, 1] }
    end
  end

  depends_on formula: "jq"

  binary "1password/1password", target: "1password"
  binary "1password/op-ssh-sign", target: "op-ssh-sign"
  binary "1password/1Password-BrowserSupport", target: "1Password-BrowserSupport"
  binary "1password/1Password-Crash-Handler", target: "1Password-Crash-Handler"
  binary "1password/1Password-LastPass-Exporter", target: "1Password-LastPass-Exporter"
  artifact "1password/resources/1password.desktop",
           target: "#{Dir.home}/.local/share/applications/1password.desktop"
  artifact "1password/resources/icons/hicolor/256x256/apps/1password.png",
           target: "#{Dir.home}/.local/share/icons/1password.png"
  artifact "1password/com.1password.1Password.policy.tpl",
           target: "#{HOMEBREW_PREFIX}/etc/polkit-1/actions/com.1password.1Password.policy"
  artifact "1password/resources/custom_allowed_browsers",
           target: "#{HOMEBREW_PREFIX}/etc/1password/custom_allowed_browsers"

  preflight_steps do
    # Rollback reuses the already-normalized payload directory.
    unless_path_exists "1password" do
      move "1password-*", "1password", source_glob: true
    end
    symlink ".", ".user-home", source_base: :home, overwrite: true
    mkdir_p ".local/share/applications", base: :home
    mkdir_p ".local/share/icons", base: :home
    # Keep file preparation inside run: sandbox path setup must not create the
    # destination directory before the payload move runs.
    run "/bin/sh", args: ["-eu", "-c", <<~'SH'], chdir: "{{staged_path}}"
      # 8.12.36 renamed the desktop file; retain the existing artifact/launcher path.
      if [ -f 1password/resources/com.onepassword.OnePassword.desktop ]; then
        mv 1password/resources/com.onepassword.OnePassword.desktop 1password/resources/1password.desktop
      fi
      sed -i 's|Exec=/opt/1Password/1password|Exec={{HOMEBREW_PREFIX}}/bin/1password|g' 1password/resources/1password.desktop
      if ! grep -qxF flatpak-session-helper 1password/resources/custom_allowed_browsers; then
        printf '\nflatpak-session-helper\n' >> 1password/resources/custom_allowed_browsers
      fi
      # Firefox's flatpak uses the xdg-desktop-portal NativeMessagingProxy instead of
      # flatpak-spawn --host, so the connecting process is xdg-native-messaging-proxy.
      if ! grep -qxF xdg-native-messaging-proxy 1password/resources/custom_allowed_browsers; then
        printf '\nxdg-native-messaging-proxy\n' >> 1password/resources/custom_allowed_browsers
      fi
      owners=$(awk -F: '$3 >= 1000 && $3 <= 9999 && $1 != "nobody" && count++ < 10 {printf "unix-user:%s ", $1}' /etc/passwd)
      sed "s/\${POLICY_OWNERS}/$owners/g" 1password/com.1password.1Password.policy.tpl > 1password/com.1password.1Password.policy
    SH
  end

  postflight_steps do
    # System policy and browser allowlist require privilege; user browser files do not.
    run "/bin/sh", args: ["-eu", "-c", <<~'SH', "--", "{{staged_path}}/1password"], sudo: true
      install -Dm0644 "$1/com.1password.1Password.policy" /etc/polkit-1/actions/com.1password.1Password.policy
      if [ -f /etc/1password/custom_allowed_browsers ]; then
        if ! grep -q '^flatpak-session-helper' /etc/1password/custom_allowed_browsers; then
          printf '\nflatpak-session-helper\n' >> /etc/1password/custom_allowed_browsers
        fi
        if ! grep -q '^xdg-native-messaging-proxy' /etc/1password/custom_allowed_browsers; then
          printf '\nxdg-native-messaging-proxy\n' >> /etc/1password/custom_allowed_browsers
        fi
      else
        install -Dm0644 "$1/resources/custom_allowed_browsers" /etc/1password/custom_allowed_browsers
      fi
      getent group onepassword >/dev/null || groupadd onepassword
    SH
    set_ownership "1password/1Password-BrowserSupport", user: "root", group: "onepassword", recursive: false
    run "/bin/chmod", args: ["2755", "{{staged_path}}/1password/1Password-BrowserSupport"], sudo: true
    set_ownership ["1password/1password", "1password/chrome-sandbox"], user: "root", group: "root", recursive: false
    run "/bin/chmod", args: ["4755", "{{staged_path}}/1password/chrome-sandbox"], sudo: true

    write_file "1PasswordWrapper.sh", <<~SH
      #!/bin/bash
      if [ "${container-}" = flatpak ]; then
        exec flatpak-spawn --host "{{HOMEBREW_PREFIX}}/bin/1Password-BrowserSupport" "$@"
      else
        exec "{{HOMEBREW_PREFIX}}/bin/1Password-BrowserSupport" "$@"
      fi
    SH
    set_permissions "1PasswordWrapper.sh", "755", recursive: false
    write_file "native-messaging-chrome.json", <<~JSON
      {
        "name": "com.1password.1password",
        "description": "1Password BrowserSupport",
        "type": "stdio",
        "allowed_origins": [
          "chrome-extension://hjlinigoblmkhjejkmbegnoaljkphmgo/",
          "chrome-extension://bkpbhnjcbehoklfkljkkbbmipaphipgl/",
          "chrome-extension://gejiddohjgogedgjnonbofjigllpkmbf/",
          "chrome-extension://khgocmkkpikpnmmkgmdnfckapcdkgfaf/",
          "chrome-extension://aeblfdkhhhdcdjpifhhbdiojplfjncoa/",
          "chrome-extension://dppgmdbiimibapkepcbdbmkaabgiofem/"
        ]
      }
    JSON
    write_file "native-messaging-firefox.json", <<~JSON
      {
        "name": "com.1password.1password",
        "description": "1Password BrowserSupport",
        "type": "stdio",
        "allowed_extensions": [
          "{0a75d802-9aed-41e7-8daa-24c067386e82}",
          "{25fc87fa-4d31-4fee-b5c1-c32a7844c063}",
          "{d634138d-c276-4fc8-924b-40a0ea21d284}"
        ]
      }
    JSON
    run "/bin/bash", chdir: "{{staged_path}}",
                     env: { "BROWSER_HOME" => "{{staged_path}}/.user-home", "JQ" => "{{HOMEBREW_PREFIX}}/bin/jq" },
                     writable_paths: [".mozilla/native-messaging-hosts", ".config/google-chrome/NativeMessagingHosts",
                                      ".config/google-chrome-beta/NativeMessagingHosts",
                                      ".config/google-chrome-unstable/NativeMessagingHosts",
                                      ".config/chromium/NativeMessagingHosts",
                                      ".config/microsoft-edge/NativeMessagingHosts",
                                      ".config/microsoft-edge-beta/NativeMessagingHosts",
                                      ".config/microsoft-edge-dev/NativeMessagingHosts",
                                      ".config/BraveSoftware/Brave-Browser/NativeMessagingHosts",
                                      ".config/BraveSoftware/Brave-Browser-Beta/NativeMessagingHosts",
                                      ".config/vivaldi/NativeMessagingHosts",
                                      ".config/vivaldi-snapshot/NativeMessagingHosts",
                                      ".config/opera/NativeMessagingHosts",
                                      ".config/opera-gx/NativeMessagingHosts",
                                      ".config/yandex/browser/NativeMessagingHosts",
                                      ".config/EcosiaBrowser/NativeMessagingHosts",
                                      ".var/app/com.google.Chrome/config/google-chrome/NativeMessagingHosts",
                                      ".var/app/com.google.ChromeDev/config/google-chrome-unstable/" \
                                      "NativeMessagingHosts",
                                      ".var/app/com.vivaldi.Vivaldi/config/vivaldi/NativeMessagingHosts",
                                      ".var/app/com.brave.Browser/config/BraveSoftware/" \
                                      "Brave-Browser/NativeMessagingHosts",
                                      ".var/app/com.brave.Browser/config/BraveSoftware/" \
                                      "Brave-Browser-Beta/NativeMessagingHosts",
                                      ".var/app/com.microsoft.Edge/config/microsoft-edge/NativeMessagingHosts",
                                      ".var/app/com.microsoft.Edge/config/microsoft-edge-beta/" \
                                      "NativeMessagingHosts",
                                      ".var/app/com.microsoft.EdgeDev/config/microsoft-edge-dev/" \
                                      "NativeMessagingHosts",
                                      ".var/app/org.chromium.Chromium/config/chromium/NativeMessagingHosts",
                                      ".var/app/io.github.ungoogled_software.ungoogled_chromium/" \
                                      "config/chromium/NativeMessagingHosts",
                                      ".var/app/com.opera.Opera/config/opera/NativeMessagingHosts",
                                      ".var/app/com.opera.opera-gx/config/opera-gx/NativeMessagingHosts",
                                      ".var/app/ru.yandex.Browser/config/yandex/browser/NativeMessagingHosts",
                                      ".var/app/org.ecosia.Browser/config/EcosiaBrowser/NativeMessagingHosts",
                                      ".local/share/flatpak"],
                     writable_base: :home, args: ["-eu", "-c", <<~'SH']
                       BROWSER_HOME=$(readlink "$BROWSER_HOME")
                       # The cask sandbox runs this script with a disposable HOME, so
                       # point flatpak at the real user installation.
                       export HOME="$BROWSER_HOME"
                       installed=""
                       if command -v flatpak >/dev/null 2>&1; then
                         if ! installed=$(flatpak list --app --columns=application 2>/dev/null); then
                           echo "Warning: 'flatpak list' failed; Chromium Flatpak browsers may not be set up." >&2
                         fi
                       fi
                       write_native_messaging_host() {
                         # $1: directory to write, $2: wrapper path recorded in the manifest,
                         # $3: source manifest to copy fields from.
                         local directory="$1" source="$3" temporary=""
                         local manifest="$directory/com.1password.1password.json"
                         # Skip immutable manifests (e.g. locked with `chattr +i` by
                         # 1password-flatpak-browser-integration) to avoid hard failure
                         # (mv EPERM) and allow coexistence. To let this cask manage it:
                         #   sudo chattr -i "$manifest"
                         if [ -f "$manifest" ] && command -v lsattr >/dev/null 2>&1 && lsattr "$manifest" 2>/dev/null | grep -q '^....i'; then
                           echo "Skipping immutable manifest $manifest (chattr +i). Run: sudo chattr -i \"$manifest\" to allow updates." >&2
                           return
                         fi
                         mkdir -p "$directory"
                         cp -f 1PasswordWrapper.sh "$directory/1PasswordWrapper.sh"
                         chmod 755 "$directory/1PasswordWrapper.sh"
                         if [ -f "$manifest" ]; then
                           # Preserve existing manifest fields, but fall back to the
                           # staged template when the file is empty or invalid JSON
                           # instead of aborting the whole postflight.
                           if [ -s "$manifest" ] && "$JQ" -e . "$manifest" >/dev/null 2>&1; then
                             source="$manifest"
                           else
                             echo "Warning: existing manifest $manifest is empty or invalid; replacing it." >&2
                           fi
                         fi
                         temporary=$(mktemp "$directory/.1password-manifest.XXXXXX")
                         trap 'rm -f "$temporary"' EXIT
                         "$JQ" --arg path "$2" '.path = $path' "$source" > "$temporary"
                         chmod 444 "$temporary"
                         mv -f "$temporary" "$manifest"
                         trap - EXIT
                       }
                       for relative in .mozilla/native-messaging-hosts \
                         .config/{google-chrome,google-chrome-beta,google-chrome-unstable,chromium,microsoft-edge,microsoft-edge-beta,microsoft-edge-dev,BraveSoftware/Brave-Browser,BraveSoftware/Brave-Browser-Beta,vivaldi,vivaldi-snapshot,opera,opera-gx,yandex/browser,EcosiaBrowser}/NativeMessagingHosts; do
                         source=native-messaging-chrome.json
                         [[ "$relative" != .mozilla/* ]] || source=native-messaging-firefox.json
                         write_native_messaging_host "$BROWSER_HOME/$relative" \
                           "$BROWSER_HOME/$relative/1PasswordWrapper.sh" "$source"
                       done
                       # Chromium-based Flatpak browsers keep their profile in the per-app home:
                       # ~/.var/app/<app-id>/config/<browser>/ on the host, seen as
                       # ~/.config/<browser>/ inside the sandbox. The manifest therefore records
                       # the in-sandbox ~/.config/... wrapper path, not the host ~/.var/app/...
                       # path. Sandbox preparation creates the config dirs in writable_paths
                       # before this script runs, so "has run at least once" cannot be tested
                       # with the config dir; gate on the per-app data dir (created by Flatpak
                       # on first run) or the installed-app list instead.
                       while IFS='|' read -r flatpak_id config_dir; do
                         if [ ! -d "$BROWSER_HOME/.var/app/$flatpak_id/data" ] && \
                            ! printf '%s\n' "$installed" | grep -qxF "$flatpak_id"; then
                           continue
                         fi
                         write_native_messaging_host \
                           "$BROWSER_HOME/.var/app/$flatpak_id/config/$config_dir/NativeMessagingHosts" \
                           "$BROWSER_HOME/.config/$config_dir/NativeMessagingHosts/1PasswordWrapper.sh" \
                           native-messaging-chrome.json
                       done <<EOF2
                       com.google.Chrome|google-chrome
                       com.google.ChromeDev|google-chrome-unstable
                       com.vivaldi.Vivaldi|vivaldi
                       com.brave.Browser|BraveSoftware/Brave-Browser
                       com.brave.Browser|BraveSoftware/Brave-Browser-Beta
                       com.microsoft.Edge|microsoft-edge
                       com.microsoft.Edge|microsoft-edge-beta
                       com.microsoft.EdgeDev|microsoft-edge-dev
                       org.chromium.Chromium|chromium
                       io.github.ungoogled_software.ungoogled_chromium|chromium
                       com.opera.Opera|opera
                       com.opera.opera-gx|opera-gx
                       ru.yandex.Browser|yandex/browser
                       org.ecosia.Browser|EcosiaBrowser
                       EOF2
                       # The wrapper runs BrowserSupport on the host via flatpak-spawn --host,
                       # which needs org.freedesktop.Flatpak on the session bus. No Flathub
                       # manifest for these browsers grants it, so add it as a user override.
                       # See caveats: this also lets anything in the browser run host commands.
                       # An existing !org.freedesktop.Flatpak opt-out is respected.
                       if command -v flatpak >/dev/null 2>&1; then
                         for flatpak_id in com.google.Chrome com.google.ChromeDev com.vivaldi.Vivaldi \
                           com.brave.Browser com.microsoft.Edge com.microsoft.EdgeDev \
                           org.chromium.Chromium io.github.ungoogled_software.ungoogled_chromium \
                           com.opera.Opera com.opera.opera-gx ru.yandex.Browser org.ecosia.Browser; do
                           printf '%s\n' "$installed" | grep -qxF "$flatpak_id" || continue
                           if flatpak override --user --show "$flatpak_id" 2>/dev/null | grep -qF '!org.freedesktop.Flatpak'; then
                             echo "Skipping $flatpak_id: existing Flatpak opt-out for org.freedesktop.Flatpak." >&2
                             continue
                           fi
                           flatpak override --user --talk-name=org.freedesktop.Flatpak "$flatpak_id" || \
                             echo "Warning: failed to override $flatpak_id. Run: flatpak override --user --talk-name=org.freedesktop.Flatpak $flatpak_id" >&2
                         done
                       fi
                     SH
    # BrowserSupport requires the payload directory itself to be root-owned too.
    set_ownership "1password", user: "root", group: "root", recursive: false
  end

  uninstall_preflight_steps do
    symlink ".", ".user-home", source_base: :home, overwrite: true
    remove "/etc/polkit-1/actions/com.1password.1Password.policy", sudo: true
    run "/bin/chown", args: ["{{user}}:", "{{staged_path}}/1password", "{{staged_path}}/1password/1password",
                             "{{staged_path}}/1password/1Password-BrowserSupport",
                             "{{staged_path}}/1password/chrome-sandbox"],
                      sudo: true
    run "/bin/bash", env: { "BROWSER_HOME" => "{{staged_path}}/.user-home" },
                     writable_paths: [".mozilla/native-messaging-hosts", ".config/google-chrome/NativeMessagingHosts",
                                      ".config/google-chrome-beta/NativeMessagingHosts",
                                      ".config/google-chrome-unstable/NativeMessagingHosts",
                                      ".config/chromium/NativeMessagingHosts",
                                      ".config/microsoft-edge/NativeMessagingHosts",
                                      ".config/microsoft-edge-beta/NativeMessagingHosts",
                                      ".config/microsoft-edge-dev/NativeMessagingHosts",
                                      ".config/BraveSoftware/Brave-Browser/NativeMessagingHosts",
                                      ".config/BraveSoftware/Brave-Browser-Beta/NativeMessagingHosts",
                                      ".config/vivaldi/NativeMessagingHosts",
                                      ".config/vivaldi-snapshot/NativeMessagingHosts",
                                      ".config/opera/NativeMessagingHosts",
                                      ".config/opera-gx/NativeMessagingHosts",
                                      ".config/yandex/browser/NativeMessagingHosts",
                                      ".config/EcosiaBrowser/NativeMessagingHosts",
                                      ".var/app/com.google.Chrome/config/google-chrome/NativeMessagingHosts",
                                      ".var/app/com.google.ChromeDev/config/google-chrome-unstable/" \
                                      "NativeMessagingHosts",
                                      ".var/app/com.vivaldi.Vivaldi/config/vivaldi/NativeMessagingHosts",
                                      ".var/app/com.brave.Browser/config/BraveSoftware/" \
                                      "Brave-Browser/NativeMessagingHosts",
                                      ".var/app/com.brave.Browser/config/BraveSoftware/" \
                                      "Brave-Browser-Beta/NativeMessagingHosts",
                                      ".var/app/com.microsoft.Edge/config/microsoft-edge/NativeMessagingHosts",
                                      ".var/app/com.microsoft.Edge/config/microsoft-edge-beta/" \
                                      "NativeMessagingHosts",
                                      ".var/app/com.microsoft.EdgeDev/config/microsoft-edge-dev/" \
                                      "NativeMessagingHosts",
                                      ".var/app/org.chromium.Chromium/config/chromium/NativeMessagingHosts",
                                      ".var/app/io.github.ungoogled_software.ungoogled_chromium/" \
                                      "config/chromium/NativeMessagingHosts",
                                      ".var/app/com.opera.Opera/config/opera/NativeMessagingHosts",
                                      ".var/app/com.opera.opera-gx/config/opera-gx/NativeMessagingHosts",
                                      ".var/app/ru.yandex.Browser/config/yandex/browser/NativeMessagingHosts",
                                      ".var/app/org.ecosia.Browser/config/EcosiaBrowser/NativeMessagingHosts",
                                      ".local/share/flatpak"],
                     writable_base: :home, args: ["-eu", "-c", <<~'SH']
                       BROWSER_HOME=$(readlink "$BROWSER_HOME")
                       # See postflight: the sandbox HOME is disposable, so flatpak
                       # must be pointed at the real user installation.
                       export HOME="$BROWSER_HOME"
                       remove_native_messaging_host() {
                         local directory="$1"
                         local manifest="$directory/com.1password.1password.json"
                         if [ -f "$manifest" ] && command -v lsattr >/dev/null 2>&1 && lsattr "$manifest" 2>/dev/null | grep -q '^....i'; then
                           echo "Skipping immutable manifest $manifest (chattr +i) on uninstall." >&2
                           return
                         fi
                         if [ -f "$manifest" ]; then
                           chmod 644 "$manifest"
                           rm -f "$manifest"
                         fi
                         rm -f "$directory/1PasswordWrapper.sh"
                       }
                       for relative in .mozilla/native-messaging-hosts \
                         .config/{google-chrome,google-chrome-beta,google-chrome-unstable,chromium,microsoft-edge,microsoft-edge-beta,microsoft-edge-dev,BraveSoftware/Brave-Browser,BraveSoftware/Brave-Browser-Beta,vivaldi,vivaldi-snapshot,opera,opera-gx,yandex/browser,EcosiaBrowser}/NativeMessagingHosts; do
                         remove_native_messaging_host "$BROWSER_HOME/$relative"
                       done
                       while IFS='|' read -r flatpak_id config_dir; do
                         remove_native_messaging_host \
                           "$BROWSER_HOME/.var/app/$flatpak_id/config/$config_dir/NativeMessagingHosts"
                       done <<EOF2
                       com.google.Chrome|google-chrome
                       com.google.ChromeDev|google-chrome-unstable
                       com.vivaldi.Vivaldi|vivaldi
                       com.brave.Browser|BraveSoftware/Brave-Browser
                       com.brave.Browser|BraveSoftware/Brave-Browser-Beta
                       com.microsoft.Edge|microsoft-edge
                       com.microsoft.Edge|microsoft-edge-beta
                       com.microsoft.EdgeDev|microsoft-edge-dev
                       org.chromium.Chromium|chromium
                       io.github.ungoogled_software.ungoogled_chromium|chromium
                       com.opera.Opera|opera
                       com.opera.opera-gx|opera-gx
                       ru.yandex.Browser|yandex/browser
                       org.ecosia.Browser|EcosiaBrowser
                       EOF2
                       # Remove the user override added in postflight so uninstalling 1Password
                       # does not leave a Chromium Flatpak browser able to run host commands.
                       # Revoke based on the override file itself, not on whether the browser
                       # is still installed, so a browser removed first cannot strand it.
                       if command -v flatpak >/dev/null 2>&1; then
                         for flatpak_id in com.google.Chrome com.google.ChromeDev com.vivaldi.Vivaldi \
                           com.brave.Browser com.microsoft.Edge com.microsoft.EdgeDev \
                           org.chromium.Chromium io.github.ungoogled_software.ungoogled_chromium \
                           com.opera.Opera com.opera.opera-gx ru.yandex.Browser org.ecosia.Browser; do
                           shown=$(flatpak override --user --show "$flatpak_id" 2>/dev/null || true)
                           printf '%s\n' "$shown" | grep -qF 'org.freedesktop.Flatpak' || continue
                           printf '%s\n' "$shown" | grep -qF '!org.freedesktop.Flatpak' && continue
                           flatpak override --user --no-talk-name=org.freedesktop.Flatpak "$flatpak_id" || true
                         done
                       fi
                     SH
  end

  caveats <<~EOS
    Chromium-based Flatpak browsers (Chrome, Chrome Dev, Brave, Vivaldi,
    Edge, Edge Dev, Chromium, Ungoogled Chromium, Opera, Opera GX, Yandex
    and Ecosia, including Brave and Edge beta branches): for each one
    already installed, this cask adds a user Flatpak override:
      flatpak override --user --talk-name=org.freedesktop.Flatpak <app-id>
    and writes the native-messaging host into
    ~/.var/app/<app-id>/config/... if the browser is installed or has
    run at least once.
    That permission lets the browser run the 1Password helper on the host
    via flatpak-spawn --host, but it also lets anything in the browser run
    host commands, weakening the Flatpak sandbox. To opt a browser out:
      flatpak override --user --no-talk-name=org.freedesktop.Flatpak <app-id>
    A browser with that opt-out in place is skipped by this cask.
    If you install a Chromium Flatpak browser after installing this cask,
    run the --talk-name command for it, or reinstall the cask. This also
    applies when XDG_DATA_HOME is set to something other than
    ~/.local/share: run the command manually in that case.
  EOS

  zap trash: [
    "~/.cache/1password",
    "~/.config/1Password",
    "~/.local/share/keyrings/1password.keyring",
  ]
end
