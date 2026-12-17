# Recording client text metrics

`WutTextMetrics/` is a throwaway addon that records what the client's font
strings report (`GetStringWidth`, `GetUnboundedStringWidth`, `GetStringHeight`,
`GetWrappedWidth`, `GetNumLines`, `IsTruncated`) for a fixed set of strings,
fonts, sizes and boxes, at 1 and 2 device pixels per UI unit and at the
screen's own scale.

1. Copy `WutTextMetrics/` into the client's `Interface/AddOns/`.
2. Log in, wait until it prints "recorded", and type `/reload`.
3. Convert the save into the spec fixture:
   `luajit scripts/text-metrics/convert.lua <path to WTF/Account/<account>/SavedVariables/WutTextMetrics.lua>`
4. Remove the addon from the client.

Record again when the client's fonts or text engine change. The values are
the client's own numbers, so they are fine to commit; the fonts are not.
