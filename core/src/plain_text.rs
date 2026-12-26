//! Text that travels between devices: what may be sent, and how it is shown.
//!
//! Text from another device is untrusted in one way files are not: it goes straight onto the
//! screen, and from there into a terminal, a chat or an address bar. So the characters that could
//! make it look different from what it is are taken out before anyone sees it, and what the user
//! copies is exactly what they saw.

/// Says why `text` may not be sent or received, or returns `None` if it may.
///
/// Refused are text over `max_bytes` of UTF-8, text with nothing to see in it, and control
/// characters other than tab and line breaks (NUL and escape sequences among them).
#[must_use]
pub fn problem(text: &str, max_bytes: usize) -> Option<&'static str> {
    if text.len() > max_bytes {
        return Some("it is too long");
    }
    let mut empty = true;
    for c in text.chars() {
        if is_forbidden_control(c) {
            return Some("it has control characters");
        }
        empty &= c.is_whitespace() || is_hidden(c);
    }
    empty.then_some("it is empty")
}

/// `text` as this device sends it: without the control characters [`problem`] refuses. Vertical
/// tabs and page breaks, which word processors and PDF viewers put on the clipboard, become line
/// breaks.
#[must_use]
pub fn without_controls(text: &str) -> String {
    text.chars()
        .filter_map(|c| match c {
            '\u{B}' | '\u{C}' | '\u{85}' => Some('\n'),
            c if is_forbidden_control(c) => None,
            c => Some(c),
        })
        .collect()
}

fn is_forbidden_control(c: char) -> bool {
    c.is_control() && !matches!(c, '\t' | '\n' | '\r')
}

/// Text made safe to look at and to copy, see [`readable`].
#[derive(Clone, PartialEq, Eq)]
pub struct Readable {
    /// What to show.
    pub text: String,
    /// How many hidden characters were left out.
    pub hidden: usize,
}

/// Only the lengths: the text can be a password.
impl std::fmt::Debug for Readable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Readable")
            .field("bytes", &self.text.len())
            .field("hidden", &self.hidden)
            .finish()
    }
}

/// `text` without hidden characters, and with every line break as `\n`.
///
/// Hidden characters (see [`is_hidden`]) can reorder what is on screen ("Trojan Source",
/// CVE-2021-42574) or make two different texts look the same. They are left out and counted
/// rather than drawn as symbols: harmless ones are common (phones put them around names and
/// numbers), and copying the text without them can never paste something nobody saw.
///
/// The joiners that emoji, Persian and Indic scripts need stay, but only between two characters
/// outside ASCII, so they cannot split up a word such as `pay`+joiner+`pal`. An emoji's variation
/// selector stays after the character it belongs to; more than one in a row could hide data.
#[must_use]
pub fn readable(text: &str) -> Readable {
    let mut out = String::with_capacity(text.len());
    let mut hidden = 0;
    // The last character that was kept, and whether it can carry a joiner or a selector.
    let mut last = '\n';
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        let c = match c {
            '\r' => {
                chars.next_if_eq(&'\n');
                '\n'
            }
            c => c,
        };
        let keep = match c {
            '\u{200C}' | '\u{200D}' => {
                !last.is_ascii()
                    && !matches!(last, '\u{200C}' | '\u{200D}')
                    && chars
                        .peek()
                        .is_some_and(|next| !next.is_ascii() && !is_hidden(*next))
            }
            '\u{FE0E}' | '\u{FE0F}' => {
                !is_hidden(last)
                    // Keycap emoji are the only ones that start with an ASCII character.
                    && (!last.is_ascii() || chars.peek() == Some(&'\u{20E3}'))
            }
            c => !is_hidden(c),
        };
        if keep {
            out.push(c);
            last = c;
        } else {
            hidden += 1;
        }
    }
    Readable { text: out, hidden }
}

/// Whether a character is normally not drawn at all, or changes the order of the text around it:
/// Unicode's `Default_Ignorable_Code_Point` property (which includes the bidirectional controls,
/// the joiners and variation selectors) and the interlinear annotation characters.
#[must_use]
pub fn is_hidden(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{034F}'
            | '\u{061C}'
            | '\u{115F}'..='\u{1160}'
            | '\u{17B4}'..='\u{17B5}'
            | '\u{180B}'..='\u{180F}'
            | '\u{200B}'..='\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{206F}'
            | '\u{3164}'
            | '\u{FE00}'..='\u{FE0F}'
            | '\u{FEFF}'
            | '\u{FFA0}'
            | '\u{FFF0}'..='\u{FFFB}'
            | '\u{1BCA0}'..='\u{1BCA3}'
            | '\u{1D173}'..='\u{1D17A}'
            | '\u{E0000}'..='\u{E0FFF}'
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const MAX: usize = 64 << 10;

    #[test]
    fn ordinary_text_is_fine_in_any_script() {
        for text in [
            "a",
            "hunter2",
            "two\nlines\tand a tab\r\nand Windows ones",
            "Selamat pagi! 早上好 صباح الخير",
            "👨‍👩‍👧 1️⃣ ❤️",
            "a\u{202E}b", // Taken out when shown, not refused.
        ] {
            assert_eq!(problem(text, MAX), None, "{text:?}");
        }
        assert_eq!(problem(&"x".repeat(MAX), MAX), None);
    }

    #[test]
    fn what_must_not_travel_is_refused() {
        for text in [
            "",
            " ",
            "\r\n\t ",
            "\u{3000}",
            "\u{200B}\u{2060}",
            "\u{3164}",
        ] {
            assert_eq!(problem(text, MAX), Some("it is empty"), "{text:?}");
        }
        for c in [
            '\0', '\u{1B}', '\u{7F}', '\u{8}', '\u{B}', '\u{85}', '\u{9B}',
        ] {
            assert_eq!(
                problem(&format!("a{c}b"), MAX),
                Some("it has control characters"),
                "{c:?}"
            );
        }
        // Bytes count, not characters.
        assert_eq!(problem(&"x".repeat(MAX + 1), MAX), Some("it is too long"));
        assert_eq!(
            problem(&"字".repeat(MAX / 3 + 1), MAX),
            Some("it is too long")
        );
    }

    #[test]
    fn control_characters_are_taken_out_before_sending() {
        assert_eq!(without_controls("a\0b\u{1B}[31mc"), "ab[31mc");
        assert_eq!(without_controls("one\u{B}two\u{C}three"), "one\ntwo\nthree");
        let fine = "tab\t, lines\r\n and 字";
        assert_eq!(without_controls(fine), fine);
    }

    #[test]
    fn hidden_characters_are_left_out_and_counted() {
        let shown = |text: &str| {
            let r = readable(text);
            (r.text, r.hidden)
        };
        // A right-to-left override that would show "exe.fdp" as "pdf.exe", and its end.
        assert_eq!(
            shown("evil\u{202E}fdp.exe\u{202C}"),
            ("evilfdp.exe".into(), 2)
        );
        assert_eq!(shown("pay\u{200B}pal\u{FEFF}"), ("paypal".into(), 2));
        assert_eq!(shown("pay\u{200D}pal"), ("paypal".into(), 1));
        // Invisible tag characters spell out ASCII nobody sees.
        assert_eq!(shown("hi\u{E0068}\u{E0069}"), ("hi".into(), 2));
        // Data hidden in a row of variation selectors.
        assert_eq!(
            shown("☺\u{FE0F}\u{FE01}\u{FE0F}\u{E0100}"),
            ("☺\u{FE0F}".into(), 3)
        );
        assert_eq!(shown("a\u{FE0F}b"), ("ab".into(), 1));
        // A joiner may not hold hands with other hidden characters.
        assert_eq!(shown("字\u{200D}\u{200D}字").1, 1);
        assert_eq!(shown("字\u{200D}"), ("字".into(), 1));
    }

    #[test]
    fn what_scripts_and_emoji_need_stays() {
        for text in ["👨‍👩‍👧", "1️⃣ #️⃣", "❤️‍🔥", "می‌خواهم", "क्‍ष", "שלום abc", "Zoë"]
        {
            assert_eq!(readable(text).text, text);
            assert_eq!(readable(text).hidden, 0, "{text:?}");
        }
    }

    #[test]
    fn line_breaks_become_plain_ones() {
        let r = readable("a\r\nb\rc\n\r\nd");
        assert_eq!(r.text, "a\nb\nc\n\nd");
        assert_eq!(r.hidden, 0);
    }

    #[test]
    fn the_text_is_not_in_debug_output() {
        assert!(!format!("{:?}", readable("hunter2")).contains("hunter2"));
    }
}
