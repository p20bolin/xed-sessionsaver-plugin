// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
namespace SessionSaverPlugin {
    // The page of a stored draft that the manager shows. Only this page
    // leaves the worker, so a large draft never reaches a GTK widget.
    internal class Excerpt : Object {
        internal const int MAX_LINES = 200;
        internal const int MAX_BYTES = 16 * 1024;
        private const int LEAD_LINES = 3;
        private const int LEAD_BYTES = 200;
        public string text;
        public int first = 1;
        public int last;
        public int total;
        // The page starts near the first unsaved change instead of the top.
        public bool skipped;

        public Excerpt (string? original, string draft) {
            int start = 0;
            // Two drafts of one file usually begin the same, so its first
            // page would tell them apart from neither the file nor each other.
            if (original != null && original != draft) {
                int change = 0;
                while (draft[change] != '\0' && draft[change] == original[change]) change++;
                start = change;
                for (int i = 0; i <= LEAD_LINES; i++) {
                    if (i > 0 && start > 0) start--;
                    while (start > 0 && !line_end (draft, start - 1)) start--;
                }
                // One very long line can hold the whole file.
                if (change - start > MAX_BYTES / 2) start = change - LEAD_BYTES;
                while (start > 0 && continues (draft, start)) start--;
            }
            int end = start;
            int shown = 1;
            while (draft[end] != '\0' && end - start < MAX_BYTES) {
                if (line_end (draft, end) && ++shown > MAX_LINES) {
                    shown--;
                    break;
                }
                end++;
            }
            // Never cut a character or a CRLF pair in half.
            while (end > start && continues (draft, end)) end--;
            if (end > start && draft[end] == '\n' && draft[end - 1] == '\r') end--;
            text = draft.substring (start, end - start);
            skipped = start > 0;
            int breaks = 0;
            for (int i = 0; draft[i] != '\0'; i++) {
                if (i == start) first = breaks + 1;
                if (line_end (draft, i)) breaks++;
            }
            if (start > 0 && draft[start] == '\0') first = breaks + 1;
            total = breaks + 1;
            last = first + shown - 1;
        }
        private static bool line_end (string s, int i) {
            return s[i] == '\n' || (s[i] == '\r' && s[i + 1] != '\n');
        }
        private static bool continues (string s, int i) { return ((uint8) s[i] & 0xc0) == 0x80; }
    }

    // What a restore would recover for one tab, without taking the set.
    internal class DraftPreview : Object {
        public Excerpt? page;
        public int64 saved_at;
        // Why there is no text, or why it is not the newest draft.
        public string note = "";
    }
}
