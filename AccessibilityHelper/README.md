# iMCP Accessibility Helper

The iMCP macOS target embeds this native helper at
`Contents/Helpers/iMCP Accessibility Helper.app`. The helper has its own code
identity and runs outside App Sandbox. iMCP stays sandboxed. Home builds still
bundle the existing Catalyst Home helper separately.

In an unlocked desktop session, choose **Request Accessibility Access** under
**iMCP Settings → General**. In **System Settings → Privacy & Security →
Accessibility**, grant access to the helper inside the signed parent app you
plan to keep. Both local probes use that grant.

With Siri open, run its fixed synthetic conversation programmatically. With
Find My already on People, run its metadata-only Accessibility probe.

```sh
helper="/path/to/iMCP.app/Contents/Helpers/iMCP Accessibility Helper.app"
log=$(mktemp)
/usr/bin/open -n -W --stdout "$log" "$helper" --args --siri-test
cat "$log"
/usr/bin/open -n -W --stdout "$log" "$helper" --args --find-my-probe
cat "$log"
rm "$log"
```

A passing Siri run prints `Native two-turn test passed` and leaves a synthetic
conversation in Siri history. The Find My probe prints control counts and
never prints a person, row, or location. It does not navigate Find My. The
opt-in Find My MCP tool uses the same helper, with a local confirmation in
iMCP before any result is shared.

The opt-in Siri service uses the same signed helper. Its MCP tool sends a prompt
to Siri's own chat window and returns the matching reply. Follow-ups use the same
authenticated helper connection until the MCP client disconnects or the session
expires. The helper leaves native Siri confirmations to the person at the Mac.
