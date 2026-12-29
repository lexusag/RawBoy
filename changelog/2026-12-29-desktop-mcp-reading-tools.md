**Claude can read the open video project (RawBoy Desktop for Mac, Debug builds, 2026-12-29)**

- First step of an MCP server for Video mode: Claude Code or Claude Desktop on the same Mac can read the open project's timeline, transcripts, pauses, speech, beats and dropped frames, and what looks, titles and transitions there are. It can't edit anything yet and gets no pictures.
- Off until you switch on *Let Claude edit* in **Settings › Claude**, which also has the set-up lines to copy. What Claude reads, words spoken in your clips included, goes to Anthropic. Release builds don't have the tab yet, and there the switch counts as off.
- The helper `rawboy-mcp` sits in the app and reaches it through a private socket: no network port, and only your own user account can connect. While the app asks something on screen, Claude is told so after 5 seconds.
