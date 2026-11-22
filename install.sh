#!/bin/bash
# Builds MDViewer, installs it to ~/Applications and links `mdv` into ~/bin.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

mkdir -p "$HOME/Applications" "$HOME/bin"
rm -rf "$HOME/Applications/MDViewer.app"
cp -R build/MDViewer.app "$HOME/Applications/"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$HOME/Applications/MDViewer.app" || true

# Make MDViewer the default app for Markdown files (reinstalling can lose it).
swift - <<'SWIFT' || echo "Note: could not set MDViewer as the default app for Markdown files"
import AppKit
import UniformTypeIdentifiers

let app = URL(fileURLWithPath: NSHomeDirectory() + "/Applications/MDViewer.app")
NSWorkspace.shared.setDefaultApplication(at: app, toOpen: UTType("net.daringfireball.markdown")!) { error in
    if let error { fputs("\(error.localizedDescription)\n", stderr) }
    exit(error == nil ? 0 : 1)
}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 30))
exit(1)
SWIFT

chmod +x mdv
ln -sf "$PWD/mdv" "$HOME/bin/mdv"

echo "Installed ~/Applications/MDViewer.app and ~/bin/mdv"
case ":$PATH:" in
  *":$HOME/bin:"*) ;;
  *) echo "Note: add ~/bin to your PATH:  echo 'export PATH=\"\$HOME/bin:\$PATH\"' >> ~/.zshrc" ;;
esac
