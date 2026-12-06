# Siri helper for macOS

This separately signed development app runs a fixed two-turn Siri test. It opens
a fresh conversation, sends a synthetic memory prompt, and checks that Siri can
recall the test word in a follow-up. It uses macOS Accessibility and does not
change iMCP's sandbox or register an MCP tool.

Build it with an existing Apple Development signing identity and a dedicated
bundle identifier. Use an unused output path.

```sh
Scripts/build-siri-helper.sh "$HOME/Applications/iMCP Siri Helper.app" \
    "Apple Development: Your Name" com.example.imcp.SiriHelper
```

Open Siri in an unlocked Mac session. In System Settings, add the signed helper
under **Privacy & Security → Accessibility** and enable it. Launch the helper
as an app so the test exercises the helper's own permission.

```sh
log=$(mktemp)
/usr/bin/open -n -W --stdout "$log" \
    "$HOME/Applications/iMCP Siri Helper.app"
cat "$log"
rm "$log"
```

A passing run prints `Native two-turn test passed`. The helper stops before
sending a prompt if it lacks Accessibility or cannot find a single Siri
window. The synthetic conversation stays in Siri's history. This probe checks
for the expected synthetic replies and does not establish completion detection
for arbitrary Siri prompts.
