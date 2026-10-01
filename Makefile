.PHONY: app run install dmg icon demo clean

app:
	@./Scripts/build.sh

run: app
	@pkill -x Faders 2>/dev/null || true
	@open build/Faders.app

install: app
	@pkill -x Faders 2>/dev/null || true
	@rm -rf /Applications/Faders.app
	@cp -R build/Faders.app /Applications/
	@open /Applications/Faders.app
	@echo "✓ Installed to /Applications/Faders.app"

dmg: app
	@./Scripts/make-dmg.sh

# Renders the promo video into docs/ (takes a few minutes).
demo:
	@swift build
	@rm -rf .build/demo-frames
	@FADERS_DEMO_VIDEO=.build/demo-frames .build/debug/Faders
	@ffmpeg -y -loglevel error -framerate 60 -i .build/demo-frames/frame_%05d.png -c:v libx264 -preset slow -crf 17 -pix_fmt yuv420p -movflags +faststart -tag:v avc1 docs/demo.mp4
	@rm -rf .build/demo-webp && mkdir -p .build/demo-webp
	@ffmpeg -y -loglevel error -i docs/demo.mp4 -vf "fps=25,scale=1200:-1:flags=lanczos" .build/demo-webp/f_%04d.png
	@img2webp -loop 0 -d 40 -kmin 0 -kmax 1 -lossy -q 72 -m 4 .build/demo-webp/f_*.png -o docs/demo.webp >/dev/null
	@echo "✓ docs/demo.mp4, docs/demo.webp"

icon:
	@swift Scripts/make-icon.swift Resources/AppIcon.icns

clean:
	@rm -rf .build build
