.PHONY: check smoke package

check:
	cargo fmt --check
	cargo clippy --locked --all-targets -- -D warnings
	cargo test --locked
	bash -n scripts/package.sh
	plutil -lint macos/Info.plist

smoke:
	@output="$$(dist/MinuteBar.app/Contents/MacOS/minutebar --smoke)" && printf '%s\n' "$$output" && test "$$output" = "MinuteBar AppKit smoke passed"

package:
	./scripts/package.sh
