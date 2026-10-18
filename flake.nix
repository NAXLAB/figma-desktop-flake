{
  description = "Unofficial Figma desktop client by IliyaBrook packaged as a flake (with a Wayland tab bar fix)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    figma-appimage = {
      url = "file+https://github.com/IliyaBrook/figma-linux/releases/download/126.10.10/figma-desktop-126.10.10-amd64.AppImage";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, figma-appimage }:
    let
      system = "x86_64-linux";
      version = "126.10.10"; # keep in sync with the input URL above
      pname = "figma-desktop";

      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      inherit (pkgs) lib appimageTools;

      # Paints Figma's tab bar with the window's own colour. Upstream leaves the
      # tab bar transparent, which renders black on native Wayland (and
      # see-through during maximize/restore). Loaded right after upstream's
      # frame-fix-wrapper.js, see `patched` below.
      tabBarFix = pkgs.writeText "tab-bar-background.js" ''
        (() => {
          if (process.platform !== 'linux') return;

          const electron = require('electron');
          const { app, BrowserWindow, webContents } = electron;

          const cssKeys = new WeakMap();
          let currentBg = null;

          // Electron colours are #RGB, #RRGGBB or #AARRGGBB. Convert to CSS and
          // ignore fully transparent values.
          const toCss = (color) => {
            if (typeof color !== 'string') return null;
            const argb = /^#([0-9a-f]{2})([0-9a-f]{6})$/i.exec(color);
            if (argb) {
              const alpha = argb[1].toLowerCase();
              if (alpha === '00') return null;
              return alpha === 'ff' ? '#' + argb[2] : '#' + argb[2] + alpha;
            }
            return /^#([0-9a-f]{3}|[0-9a-f]{6})$/i.test(color) ? color : null;
          };

          // Only touch the shell page (the one that loads desktop_shell.js),
          // never the figma.com pages inside tabs.
          const apply = async (wc) => {
            try {
              if (!currentBg || wc.isDestroyed()) return;
              const isShell = await wc.executeJavaScript(
                "!!document.querySelector('script[src$=\"desktop_shell.js\"]')"
              );
              if (!isShell) return;
              const key = await wc.insertCSS(
                '[class*="tab_bar--container"]{background-color:' + currentBg + ' !important}'
              );
              const previous = cssKeys.get(wc);
              cssKeys.set(wc, key);
              if (previous) await wc.removeInsertedCSS(previous).catch(() => {});
            } catch (_err) {
              // The page may be navigating or gone; the next dom-ready or
              // colour change tries again.
            }
          };

          const setBackground = (color) => {
            const css = toCss(color);
            if (!css || css === currentBg) return;
            currentBg = css;
            for (const wc of webContents.getAllWebContents()) apply(wc);
          };

          // Figma sets the window colour per theme with setBackgroundColor, so
          // follow it.
          const proto = BrowserWindow.prototype;
          const originalSetBackgroundColor = proto.setBackgroundColor;
          proto.setBackgroundColor = function (color) {
            setBackground(color);
            return originalSetBackgroundColor.apply(this, arguments);
          };

          app.on('web-contents-created', (_event, wc) => {
            wc.on('dom-ready', () => {
              if (!currentBg) {
                for (const win of BrowserWindow.getAllWindows()) {
                  if (win.isDestroyed()) continue;
                  setBackground(win.getBackgroundColor());
                  if (currentBg) break;
                }
              }
              apply(wc);
            });
          });

          console.log('[Frame Fix] Tab bar background fix loaded');
        })();
      '';

      extracted = appimageTools.extract {
        inherit pname version;
        src = figma-appimage;
      };

      # Unpack the app's app.asar, add the fix module, load it from upstream's
      # wrapper, and repack. Fails loudly (with a listing of what was found) if
      # upstream changes the layout, instead of silently skipping the fix.
      patched = pkgs.runCommand "${pname}-${version}-patched" { nativeBuildInputs = [ pkgs.asar ]; } ''
        cp -a ${extracted} $out
        chmod -R u+w $out

        resources=$out/usr/lib/node_modules/electron/dist/resources
        if [ ! -f "$resources/app.asar" ]; then
          echo "app.asar not found at $resources; found:"
          find $out -name app.asar
          exit 1
        fi

        asar extract "$resources/app.asar" "$TMPDIR/app"
        if [ ! -f "$TMPDIR/app/frame-fix-wrapper.js" ]; then
          echo "frame-fix-wrapper.js not found in app.asar; top level is:"
          ls "$TMPDIR/app"
          exit 1
        fi

        cp ${tabBarFix} "$TMPDIR/app/tab-bar-background.js"
        printf "\nrequire('./tab-bar-background.js');\n" >> "$TMPDIR/app/frame-fix-wrapper.js"

        asar pack "$TMPDIR/app" "$resources/app.asar"
      '';

      figma-desktop = appimageTools.wrapAppImage {
        inherit pname version;
        src = patched;

        nativeBuildInputs = [ pkgs.makeWrapper ];

        extraInstallCommands = ''
          install -Dm444 ${patched}/io.github.nickvdp.figma-desktop-linux.desktop \
            $out/share/applications/figma-desktop.desktop
          install -Dm444 ${patched}/io.github.nickvdp.figma-desktop-linux.png \
            $out/share/icons/hicolor/256x256/apps/io.github.nickvdp.figma-desktop-linux.png

          substituteInPlace $out/share/applications/figma-desktop.desktop \
            --replace 'Exec=AppRun %u' 'Exec=figma-desktop %u'

          wrapProgram $out/bin/figma-desktop \
            --add-flags "--ozone-platform=wayland --enable-features=WaylandWindowDecorations"
        '';

        meta = {
          description = "Unofficial Figma desktop client (community AppImage build)";
          homepage = "https://github.com/IliyaBrook/figma-linux";
          license = lib.licenses.unfree;
          platforms = [ "x86_64-linux" ];
          mainProgram = "figma-desktop";
        };
      };
    in
    {
      packages.${system} = {
        default = figma-desktop;
        inherit figma-desktop;
      };

      nixosModules.default = {
        environment.systemPackages = [ figma-desktop ];
      };
    };
}