use std::collections::HashSet;
use std::sync::LazyLock;

use regex::Regex;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CueCategory {
    SentenceReset,
    InlineRepair,
    AnchoredRepairOnly,
}

#[derive(Debug, Clone)]
struct CueMatch {
    start: usize,
    end: usize,
    category: CueCategory,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SlotType {
    Currency,
    Time,
    Number,
    Weekday,
    Month,
    Ordinal,
    Direction(usize),
}

#[derive(Debug, Clone)]
struct WordToken {
    text: String,
    lower: String,
    cleaned_lower: String,
    start: usize,
    end: usize,
}

static DETERMINERS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "our", "his", "her",
        "their", "its", "another", "other", "each", "every", "some", "any", "both", "all",
    ]
    .into_iter()
    .collect()
});

static PREPOSITIONS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "to", "for", "at", "on", "in", "by", "with", "from", "around", "about", "into", "onto",
        "of", "over", "under", "near",
    ]
    .into_iter()
    .collect()
});

static STOPWORDS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    let mut set: HashSet<&'static str> = DETERMINERS
        .iter()
        .copied()
        .chain(PREPOSITIONS.iter().copied())
        .collect();
    for w in ["and", "or", "but", "is", "are", "was", "were", "be", "it", "of"] {
        set.insert(w);
    }
    set
});

static WEEKDAYS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "mon",
        "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun", "today", "tomorrow",
        "yesterday",
    ]
    .into_iter()
    .collect()
});

static MONTHS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug",
        "sep", "sept", "oct", "nov", "dec",
    ]
    .into_iter()
    .collect()
});

static NUMBER_WORDS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million", "billion", "half", "quarter", "dozen",
    ]
    .into_iter()
    .collect()
});

static ORDINAL_WORDS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
        "tenth", "eleventh", "twelfth", "last",
    ]
    .into_iter()
    .collect()
});

static DIRECTION_GROUPS: LazyLock<Vec<HashSet<&'static str>>> = LazyLock::new(|| {
    vec![
        ["left", "right", "center", "middle"].into_iter().collect(),
        ["up", "down"].into_iter().collect(),
        ["top", "bottom"].into_iter().collect(),
        ["north", "south", "east", "west"].into_iter().collect(),
        ["front", "back"].into_iter().collect(),
        ["before", "after"].into_iter().collect(),
        ["next", "previous", "prior", "last"].into_iter().collect(),
        ["in", "out", "inside", "outside"].into_iter().collect(),
        ["on", "off"].into_iter().collect(),
        ["yes", "no"].into_iter().collect(),
        ["true", "false"].into_iter().collect(),
        ["more", "less", "fewer"].into_iter().collect(),
        ["earlier", "later"].into_iter().collect(),
        ["higher", "lower"].into_iter().collect(),
        ["bigger", "smaller", "larger"].into_iter().collect(),
        ["faster", "slower"].into_iter().collect(),
        ["am", "pm"].into_iter().collect(),
        [
            "red", "blue", "green", "yellow", "orange", "purple", "pink", "black", "white",
            "gray", "grey", "brown",
        ]
        .into_iter()
        .collect(),
        ["open", "close"].into_iter().collect(),
        ["enable", "disable"].into_iter().collect(),
        ["enabled", "disabled"].into_iter().collect(),
        ["add", "remove", "delete"].into_iter().collect(),
        ["start", "stop"].into_iter().collect(),
        ["show", "hide"].into_iter().collect(),
        ["dark", "light"].into_iter().collect(),
        ["new", "old"].into_iter().collect(),
        ["public", "private"].into_iter().collect(),
        ["local", "remote"].into_iter().collect(),
        ["primary", "secondary"].into_iter().collect(),
    ]
});

/// Rust regex has no lookbehind, so each cue regex captures the boundary character in group 1
/// and the cue body in group 2.
static CUE_SPECS: LazyLock<Vec<(Regex, CueCategory)>> = LazyLock::new(|| {
    let lead = r"(?:(?:oh|uh|um|erm)[,.;:!?\-—\s]+)*";
    let apol = format!(
        "{lead}(?:(?:oops|whoops|sorry|i['’]m\\s+sorry|my\\s+bad|wait|hold\\s+on|no|actually)[,.;:!?\\-—\\s]+)*"
    );

    let specs: Vec<(String, CueCategory)> = vec![
        // Tier 1: Sentence-scoped reset cues
        (
            format!(
                r"(?i)([\s,.;:!?—\-])({apol}(?:let\s+me\s+rephrase(?:\s+that)?|rephrase\s+that|let\s+me\s+start\s+over|start\s+over|scratch\s+that|forget\s+that|disregard\s+that)(?:[,.;:!?\-—]+\s*|\s+|$))"
            ),
            CueCategory::SentenceReset,
        ),
        (
            format!(
                r"(?i)([\s,.;:!?—\-])({lead}(?:(?:oops|whoops|sorry|i['’]m\s+sorry)[,.;:!?\-—\s]+|(?:wait|no)[,.;:!?\-—]+\s*)correction(?:[,.;:!?\-—]+\s*|\s+))"
            ),
            CueCategory::SentenceReset,
        ),
        (
            format!(r"(?i)([\s,.;:!?—\-])({lead}never\s*mind[,.;:!?\-—]+\s+)"),
            CueCategory::SentenceReset,
        ),
        // Tier 2/3: Compound apologetic / interjection inline repairs
        (
            format!(
                r"(?i)([\s,.;:!?—\-])({lead}(?:oops|whoops)[,.;:!?\-—\s]+(?:(?:i['’]m\s+sorry|sorry|my\s+bad|no|wait|actually)[,.;:!?\-—\s]+)*(?:i\s+mean(?:t(?:\s+to\s+say)?)?|make\s+(?:it|that)|change\s+(?:it|that)\s+to|actually|no|wait)?[,.;:!?\-—\s]*)"
            ),
            CueCategory::InlineRepair,
        ),
        (
            format!(
                r"(?i)([\s,.;:!?—\-])({lead}(?:no|wait|hold\s+on)[,.;:!?\-—\s]+(?:(?:oh|no|wait|sorry|i['’]m\s+sorry|my\s+bad|actually)[,.;:!?\-—\s]+)*(?:sorry|i['’]m\s+sorry|my\s+bad|wait|no|actually|i\s+mean(?:t(?:\s+to\s+say)?)?|make\s+(?:it|that)|change\s+(?:it|that)\s+to)(?:[,.;:!?\-—\s]+(?:no|wait|sorry|actually|i\s+mean(?:t(?:\s+to\s+say)?)?))*[,.;:!?\-—\s]*)"
            ),
            CueCategory::InlineRepair,
        ),
        (
            r"(?i)([\s,.;:!?—\-])(oh[,.;:!?\-—\s]+(?:sorry|i['’]m\s+sorry|my\s+bad|wait|actually|i\s+mean(?:t(?:\s+to\s+say)?)?|make\s+(?:it|that)|change\s+(?:it|that)\s+to)(?:[,.;:!?\-—\s]+(?:no|wait|sorry|actually|i\s+mean(?:t(?:\s+to\s+say)?)?))*[,.;:!?\-—\s]*)"
                .to_string(),
            CueCategory::InlineRepair,
        ),
        (
            format!(
                r"(?i)([\s,.;:!?—\-])({lead}(?:i['’]m\s+sorry|sorry|my\s+bad)[,.;:!?\-—\s]+(?:(?:no|wait|actually)[,.;:!?\-—\s]+)*(?:i\s+mean(?:t(?:\s+to\s+say)?)?|make\s+(?:it|that)|change\s+(?:it|that)\s+to|actually|no|wait)[,.;:!?\-—\s]*)"
            ),
            CueCategory::InlineRepair,
        ),
        (
            r"(?i)([\s,.;:!?—\-])((?:my\s+bad|actually[,\s]+no|actually[,\s]+wait|actually[,\s]+make\s+(?:it|that)|make\s+that|i\s+meant\s+to\s+say|i\s+meant|or\s+rather)(?:[,.;:!?\-—]+\s*|\s+))"
                .to_string(),
            CueCategory::InlineRepair,
        ),
        (
            r"(?i)([,.;:!?—\-]\s+)((?:i['’]m\s+sorry|sorry|i\s+mean|actually)(?:[,.;:!?\-—]+\s+))"
                .to_string(),
            CueCategory::InlineRepair,
        ),
        (
            r"(?i)([,.;:!?—\-]\s+)(i\s+mean\s+)".to_string(),
            CueCategory::InlineRepair,
        ),
        (
            r"(?i)([,.;:!?—\-]\s+)((?:wait|hold\s+on)(?:[,.;:!?\-—]+\s+))".to_string(),
            CueCategory::AnchoredRepairOnly,
        ),
    ];

    specs
        .into_iter()
        .map(|(pat, cat)| (Regex::new(&pat).expect("valid self-correction cue regex"), cat))
        .collect()
});

static SENTENCE_BREAK_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[.!?]\s+").expect("valid sentence break regex"));
static CLAUSE_END_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[.!?](?:\s+|$)").expect("valid clause end regex"));
static TOKEN_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\S+").expect("valid token regex"));
static CLOCK_TIME_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^\d{1,2}(?::\d{2})?(?:am|pm)$|^\d{1,2}:\d{2}$").expect("valid clock time regex")
});
static ORDINAL_NUM_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^\d+(?:st|nd|rd|th)$").expect("valid ordinal regex"));

/// Pure-Rust zero-LLM spoken self-correction resolver matching OmniCadence's Swift `SelfCorrectionResolver`.
pub fn resolve_self_corrections(raw: &str) -> String {
    let mut current = collapse_whitespace(raw);
    if current.is_empty() {
        return current;
    }

    for _ in 0..4 {
        let Some(cue) = find_first_cue(&current) else {
            break;
        };

        let before_raw = &current[..cue.start];
        let after_raw = current[cue.end..]
            .trim_matches(|c: char| c.is_whitespace() || matches!(c, ',' | ';' | ':' | '—' | '-'));

        if before_raw.trim().is_empty() {
            break;
        }

        let (earlier, current_sentence, trailing_punct) = split_current_sentence(before_raw);
        if current_sentence.is_empty() {
            break;
        }

        match cue.category {
            CueCategory::SentenceReset => {
                let replacement = if after_raw.is_empty() {
                    String::new()
                } else {
                    capitalize_first_if_needed(after_raw)
                };
                current = collapse_whitespace(&join_sentences(&earlier, &replacement));
            }
            CueCategory::InlineRepair => {
                if after_raw.is_empty() {
                    break;
                }
                let (leading_clause, remainder) = split_leading_clause(after_raw);

                if let Some(swapped) =
                    try_typed_slot_swap(&current_sentence, &leading_clause, &trailing_punct)
                {
                    let combined = append_remainder(&swapped, &remainder);
                    current = collapse_whitespace(&join_sentences(&earlier, &combined));
                    continue;
                }

                if let Some(spliced) =
                    try_anchor_splice(&current_sentence, &leading_clause, &trailing_punct)
                {
                    let combined = append_remainder(&spliced, &remainder);
                    current = collapse_whitespace(&join_sentences(&earlier, &combined));
                    continue;
                }

                // Standalone full clause replacement when >= 4 words
                if tokenize(&leading_clause).len() >= 4 {
                    let rep = capitalize_first_if_needed(after_raw);
                    current = collapse_whitespace(&join_sentences(&earlier, &rep));
                }
                break;
            }
            CueCategory::AnchoredRepairOnly => {
                if after_raw.is_empty() {
                    break;
                }
                let (leading_clause, remainder) = split_leading_clause(after_raw);

                if let Some(swapped) =
                    try_typed_slot_swap(&current_sentence, &leading_clause, &trailing_punct)
                {
                    let combined = append_remainder(&swapped, &remainder);
                    current = collapse_whitespace(&join_sentences(&earlier, &combined));
                    continue;
                }

                if let Some(spliced) =
                    try_anchor_splice(&current_sentence, &leading_clause, &trailing_punct)
                {
                    let combined = append_remainder(&spliced, &remainder);
                    current = collapse_whitespace(&join_sentences(&earlier, &combined));
                    continue;
                }

                let base_tokens = tokenize(&current_sentence);
                let rep_tokens = tokenize(&leading_clause);
                if rep_tokens.len() >= 3
                    && !base_tokens.is_empty()
                    && base_tokens[0].cleaned_lower == rep_tokens[0].cleaned_lower
                    && !STOPWORDS.contains(rep_tokens[0].cleaned_lower.as_str())
                {
                    let rep = capitalize_first_if_needed(after_raw);
                    current = collapse_whitespace(&join_sentences(&earlier, &rep));
                    continue;
                }
                break;
            }
        }
    }

    current
}

fn find_first_cue(text: &str) -> Option<CueMatch> {
    let mut best: Option<CueMatch> = None;
    for (re, category) in CUE_SPECS.iter() {
        let Some(caps) = re.captures(text) else {
            continue;
        };
        let Some(body) = caps.get(2) else {
            continue;
        };
        if body.start() == 0 {
            continue;
        }
        let candidate = CueMatch {
            start: body.start(),
            end: body.end(),
            category: *category,
        };
        match &best {
            Some(existing) => {
                if candidate.start < existing.start
                    || (candidate.start == existing.start
                        && (candidate.end - candidate.start) > (existing.end - existing.start))
                {
                    best = Some(candidate);
                }
            }
            None => best = Some(candidate),
        }
    }
    best
}

fn split_current_sentence(before: &str) -> (String, String, String) {
    let mut trimmed = before.trim().to_string();
    let mut trailing_punct = String::new();
    if let Some(last) = trimmed.chars().last() {
        if matches!(last, '.' | '!' | '?') {
            trailing_punct.push(last);
            trimmed.pop();
        } else {
            while let Some(c) = trimmed.chars().last() {
                if matches!(c, ',' | ';' | ':' | '-' | '—') {
                    trimmed.pop();
                } else {
                    break;
                }
            }
        }
    }
    let trimmed = trimmed.trim();
    if trimmed.is_empty() {
        return (String::new(), String::new(), trailing_punct);
    }

    if let Some(last_break) = SENTENCE_BREAK_RE.find_iter(trimmed).last() {
        let earlier = trimmed[..last_break.end()].trim().to_string();
        let current = trimmed[last_break.end()..].trim().to_string();
        return (earlier, current, trailing_punct);
    }
    (String::new(), trimmed.to_string(), trailing_punct)
}

fn split_leading_clause(after: &str) -> (String, String) {
    let trimmed = after.trim();
    if let Some(m) = CLAUSE_END_RE.find(trimmed) {
        let clause_end = m.start() + 1;
        let leading = trimmed[..clause_end].trim().to_string();
        let rest = trimmed[m.end()..].trim().to_string();
        return (leading, rest);
    }
    (trimmed.to_string(), String::new())
}

fn try_anchor_splice(
    current_sentence: &str,
    replacement_clause: &str,
    preserve_punct: &str,
) -> Option<String> {
    let base_tokens = tokenize(current_sentence);
    let rep_tokens = tokenize(replacement_clause);
    if base_tokens.is_empty() || rep_tokens.is_empty() || rep_tokens.len() > base_tokens.len() + 2 {
        return None;
    }

    let rep_punct = trailing_sentence_punct(replacement_clause);
    let final_punct = if rep_punct.is_empty() {
        preserve_punct
    } else {
        rep_punct
    };

    let min_start = base_tokens.len().saturating_sub(rep_tokens.len() + 3);
    let mut best_index: Option<usize> = None;
    let mut best_score = 0.0_f64;

    for start_idx in min_start..base_tokens.len() {
        let score = alignment_score(&base_tokens[start_idx..], &rep_tokens);
        if score > best_score {
            best_score = score;
            best_index = Some(start_idx);
        }
    }

    let splice_idx = best_index?;
    if best_score < 1.6 {
        return None;
    }

    let prefix = if splice_idx == 0 {
        String::new()
    } else {
        current_sentence[..base_tokens[splice_idx].start]
            .trim()
            .to_string()
    };

    let cleaned_rep = strip_trailing_sentence_punct(replacement_clause);
    let adjusted = if prefix.is_empty() {
        capitalize_first_if_needed(cleaned_rep)
    } else {
        adjust_casing_mid_sentence(cleaned_rep, &base_tokens[splice_idx].text)
    };

    let joined = if prefix.is_empty() {
        adjusted
    } else {
        format!("{prefix} {adjusted}")
    };
    Some(if final_punct.is_empty() {
        joined
    } else {
        format!("{joined}{final_punct}")
    })
}

fn alignment_score(suffix: &[WordToken], replacement: &[WordToken]) -> f64 {
    let m = suffix.len();
    let n = replacement.len();
    if m == 0 || n == 0 || n == 1 {
        return 0.0;
    }

    let s0 = suffix[0].cleaned_lower.as_str();
    let r0 = replacement[0].cleaned_lower.as_str();
    let lead_compatible = s0 == r0
        || (DETERMINERS.contains(s0) && DETERMINERS.contains(r0))
        || (PREPOSITIONS.contains(s0) && PREPOSITIONS.contains(r0));
    let tail_same_content = suffix.last().map(|t| t.cleaned_lower.as_str())
        == replacement.last().map(|t| t.cleaned_lower.as_str())
        && !STOPWORDS.contains(replacement.last().map(|t| t.cleaned_lower.as_str()).unwrap_or(""));

    let length_diff = m.abs_diff(n);
    let max_allowed = if lead_compatible && tail_same_content { 3 } else { 2 };
    if length_diff > max_allowed {
        return 0.0;
    }
    if m.max(n) >= 3
        && !(lead_compatible && tail_same_content)
        && (m.min(n) as f64 / m.max(n) as f64) < 0.55
    {
        return 0.0;
    }

    let mut score = 0.0_f64;
    let mut matched_positions = 0usize;
    let mut matched_content_words = 0usize;

    if s0 == r0 {
        score += 1.4;
        matched_positions += 1;
        if !STOPWORDS.contains(s0) {
            matched_content_words += 1;
        }
    } else if DETERMINERS.contains(s0) && DETERMINERS.contains(r0) {
        score += 1.2;
        matched_positions += 1;
    } else if PREPOSITIONS.contains(s0) && PREPOSITIONS.contains(r0) {
        score += 1.0;
        matched_positions += 1;
    }

    let suffix_bag: HashSet<&str> = suffix[1..].iter().map(|t| t.cleaned_lower.as_str()).collect();
    for tok in &replacement[1..] {
        if suffix_bag.contains(tok.cleaned_lower.as_str()) {
            matched_positions += 1;
            if STOPWORDS.contains(tok.cleaned_lower.as_str()) {
                score += 0.45;
            } else {
                score += 1.0;
                matched_content_words += 1;
            }
        }
    }

    if let (Some(sl), Some(rl)) = (suffix.last(), replacement.last()) {
        if let (Some(st), Some(rt)) = (classify_token(sl), classify_token(rl)) {
            if st == rt {
                score += 0.9;
            }
        }
    }

    score -= (length_diff as f64) * 0.35;

    if n == 2 {
        if m != 2 {
            return 0.0;
        }
        let lead_matched = s0 == r0 || (DETERMINERS.contains(s0) && DETERMINERS.contains(r0));
        let tail_same = suffix[1].cleaned_lower == replacement[1].cleaned_lower
            && !STOPWORDS.contains(replacement[1].cleaned_lower.as_str());
        return if lead_matched || tail_same {
            score.max(1.7)
        } else {
            0.0
        };
    }

    let overlap_ratio = matched_positions as f64 / m.max(n) as f64;
    if matched_content_words >= 1 || overlap_ratio >= 0.6 {
        score
    } else {
        0.0
    }
}

fn try_typed_slot_swap(
    current_sentence: &str,
    replacement_clause: &str,
    preserve_punct: &str,
) -> Option<String> {
    let rep_cleaned = strip_trailing_sentence_punct(replacement_clause);
    let rep_tokens = tokenize(rep_cleaned);
    if rep_tokens.is_empty() || rep_tokens.len() > 2 {
        return None;
    }

    let Some(rep_slot) = classify_span(&rep_tokens) else {
        if rep_tokens.len() == 1 {
            return try_single_proper_noun_swap(
                current_sentence,
                &rep_tokens[0],
                replacement_clause,
                preserve_punct,
            );
        }
        return None;
    };

    let base_tokens = tokenize(current_sentence);
    if base_tokens.is_empty() {
        return None;
    }

    let rep_punct = trailing_sentence_punct(replacement_clause);
    let final_punct = if rep_punct.is_empty() {
        preserve_punct
    } else {
        rep_punct
    };

    let mut target_range: Option<(usize, usize)> = None;
    let mut idx = base_tokens.len();
    while idx > 0 {
        idx -= 1;
        if idx >= 1 {
            let pair = [base_tokens[idx - 1].clone(), base_tokens[idx].clone()];
            if classify_span(&pair) == Some(rep_slot) {
                target_range = Some((pair[0].start, pair[1].end));
                break;
            }
        }
        if classify_token(&base_tokens[idx]) == Some(rep_slot) {
            target_range = Some((base_tokens[idx].start, base_tokens[idx].end));
            break;
        }
    }

    let (start, end) = target_range?;
    let original_span = &current_sentence[start..end];
    let orig_trail = trailing_punct_only(original_span);
    let effective_rep = if start == 0 {
        capitalize_first_if_needed(rep_cleaned)
    } else {
        adjust_casing_mid_sentence(rep_cleaned, original_span)
    };

    let mut updated = String::new();
    updated.push_str(&current_sentence[..start]);
    updated.push_str(&effective_rep);
    updated.push_str(orig_trail);
    updated.push_str(&current_sentence[end..]);

    let trimmed = strip_trailing_sentence_punct(&updated);
    Some(if final_punct.is_empty() {
        trimmed.to_string()
    } else {
        format!("{trimmed}{final_punct}")
    })
}

fn try_single_proper_noun_swap(
    current_sentence: &str,
    rep_word: &WordToken,
    replacement_clause: &str,
    preserve_punct: &str,
) -> Option<String> {
    let rep_raw = rep_word.text.trim_matches(|c: char| !c.is_alphanumeric());
    if rep_raw.len() < 2
        || !rep_raw.chars().next().is_some_and(|c| c.is_uppercase())
        || STOPWORDS.contains(rep_word.cleaned_lower.as_str())
    {
        return None;
    }

    let base_tokens = tokenize(current_sentence);
    if base_tokens.len() < 2 {
        return None;
    }

    let mut target_range: Option<(usize, usize)> = None;
    for tok in base_tokens[1..].iter().rev() {
        let bare = tok.text.trim_matches(|c: char| !c.is_alphanumeric());
        if bare.len() >= 2
            && bare.chars().next().is_some_and(|c| c.is_uppercase())
            && bare != "I"
            && !bare.starts_with("I'")
            && !bare.starts_with("I’")
        {
            target_range = Some((tok.start, tok.end));
            break;
        }
    }

    let (start, end) = target_range?;
    let orig_trail = trailing_punct_only(&current_sentence[start..end]);
    let mut updated = String::new();
    updated.push_str(&current_sentence[..start]);
    updated.push_str(rep_raw);
    updated.push_str(orig_trail);
    updated.push_str(&current_sentence[end..]);

    let trimmed = strip_trailing_sentence_punct(&updated);
    let rep_punct = trailing_sentence_punct(replacement_clause);
    let final_punct = if rep_punct.is_empty() {
        preserve_punct
    } else {
        rep_punct
    };
    Some(if final_punct.is_empty() {
        trimmed.to_string()
    } else {
        format!("{trimmed}{final_punct}")
    })
}

fn classify_span(tokens: &[WordToken]) -> Option<SlotType> {
    if tokens.len() == 1 {
        return classify_token(&tokens[0]);
    }
    if tokens.len() == 2 {
        let first = tokens[0].cleaned_lower.as_str();
        let second = tokens[1].cleaned_lower.as_str();
        if (is_numeric(first) || CLOCK_TIME_RE.is_match(first))
            && matches!(second, "am" | "pm" | "a.m" | "p.m")
        {
            return Some(SlotType::Time);
        }
        if is_numeric(first)
            && matches!(
                second,
                "dollar" | "dollars" | "buck" | "bucks" | "euro" | "euros" | "pound" | "pounds" | "cent" | "cents"
            )
        {
            return Some(SlotType::Currency);
        }
    }
    None
}

fn classify_token(tok: &WordToken) -> Option<SlotType> {
    let raw = tok
        .lower
        .trim_matches(|c: char| matches!(c, '.' | ',' | '!' | '?' | ';' | ':' | '"' | '\'' | '(' | ')' | '[' | ']'));
    if raw.is_empty() {
        return None;
    }
    if let Some(rest) = raw.strip_prefix('$').or_else(|| raw.strip_prefix('€')).or_else(|| raw.strip_prefix('£')) {
        if is_numeric(rest) {
            return Some(SlotType::Currency);
        }
    }
    if CLOCK_TIME_RE.is_match(raw) || matches!(raw, "noon" | "midnight") {
        return Some(SlotType::Time);
    }
    if ORDINAL_NUM_RE.is_match(raw) || ORDINAL_WORDS.contains(raw) {
        return Some(SlotType::Ordinal);
    }
    if is_numeric(raw) || NUMBER_WORDS.contains(raw) {
        return Some(SlotType::Number);
    }
    if WEEKDAYS.contains(raw) {
        return Some(SlotType::Weekday);
    }
    if MONTHS.contains(raw) {
        return Some(SlotType::Month);
    }
    for (idx, group) in DIRECTION_GROUPS.iter().enumerate() {
        if group.contains(raw) {
            return Some(SlotType::Direction(idx));
        }
    }
    None
}

fn is_numeric(s: &str) -> bool {
    let stripped = s.replace(',', "").replace('%', "");
    !stripped.is_empty() && stripped.parse::<f64>().is_ok()
}

fn tokenize(text: &str) -> Vec<WordToken> {
    TOKEN_RE
        .find_iter(text)
        .map(|m| {
            let raw = m.as_str();
            let lower = raw.to_ascii_lowercase();
            let cleaned = lower
                .trim_matches(|c: char| !c.is_alphanumeric() && c != '\'' && c != '’' && c != '$')
                .to_string();
            WordToken {
                text: raw.to_string(),
                lower,
                cleaned_lower: cleaned,
                start: m.start(),
                end: m.end(),
            }
        })
        .collect()
}

fn join_sentences(earlier: &str, current: &str) -> String {
    match (earlier.trim(), current.trim()) {
        ("", c) => c.to_string(),
        (e, "") => e.to_string(),
        (e, c) => format!("{e} {c}"),
    }
}

fn append_remainder(base: &str, remainder: &str) -> String {
    match (base.trim(), remainder.trim()) {
        (b, "") => b.to_string(),
        ("", r) => r.to_string(),
        (b, r) => format!("{b} {r}"),
    }
}

fn trailing_sentence_punct(s: &str) -> &str {
    let trimmed = s.trim();
    if trimmed.ends_with('.') {
        "."
    } else if trimmed.ends_with('!') {
        "!"
    } else if trimmed.ends_with('?') {
        "?"
    } else {
        ""
    }
}

fn trailing_punct_only(s: &str) -> &str {
    let bytes = s.as_bytes();
    let mut start = bytes.len();
    while start > 0 && matches!(bytes[start - 1], b',' | b'.' | b';' | b':' | b'!' | b'?') {
        start -= 1;
    }
    &s[start..]
}

fn strip_trailing_sentence_punct(s: &str) -> &str {
    s.trim().trim_end_matches(['.', '!', '?']).trim()
}

fn capitalize_first_if_needed(s: &str) -> String {
    let mut chars = s.chars();
    match chars.next() {
        Some(first) if first.is_lowercase() => {
            format!("{}{}", first.to_uppercase(), chars.as_str())
        }
        _ => s.to_string(),
    }
}

fn adjust_casing_mid_sentence(rep: &str, original_lead: &str) -> String {
    let mut chars = rep.chars();
    let Some(first) = chars.next() else {
        return String::new();
    };
    if !first.is_uppercase() {
        return rep.to_string();
    }
    if original_lead.chars().next().is_some_and(|c| c.is_uppercase()) {
        return rep.to_string();
    }
    let first_word = rep.split_whitespace().next().unwrap_or(rep);
    let cleaned = first_word.trim_matches(|c: char| !c.is_alphanumeric() && c != '\'' && c != '’');
    if cleaned == "I" || cleaned.starts_with("I'") || cleaned.starts_with("I’") {
        return rep.to_string();
    }
    if cleaned.len() >= 2
        && cleaned.chars().any(|c| c.is_alphabetic())
        && cleaned == cleaned.to_uppercase()
    {
        return rep.to_string();
    }
    let lower_first = cleaned.to_ascii_lowercase();
    if WEEKDAYS.contains(lower_first.as_str()) || MONTHS.contains(lower_first.as_str()) {
        return rep.to_string();
    }
    format!("{}{}", first.to_lowercase(), chars.as_str())
}

fn collapse_whitespace(s: &str) -> String {
    let joined = s.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut out = String::with_capacity(joined.len());
    let chars: Vec<char> = joined.chars().collect();
    for i in 0..chars.len() {
        if chars[i] == ' '
            && i + 1 < chars.len()
            && matches!(chars[i + 1], ',' | '.' | ';' | ':' | '!' | '?')
        {
            continue;
        }
        out.push(chars[i]);
    }
    out.trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_natural_oh_no_sorry_and_anchor_splices() {
        assert_eq!(
            resolve_self_corrections("Hey, let's go to the house. Oh no, sorry, the other house"),
            "Hey, let's go to the other house."
        );
        assert_eq!(
            resolve_self_corrections("Let's look at this page to the right. Oops, I mean the page to the left."),
            "Let's look at the page to the left."
        );
        assert_eq!(
            resolve_self_corrections("First check the metrics. Let's look at this page to the right. Oops, I mean the page to the left."),
            "First check the metrics. Let's look at the page to the left."
        );
    }

    #[test]
    fn resolves_typed_slot_and_proper_noun_swaps() {
        assert_eq!(
            resolve_self_corrections("Change the timeout to 30 seconds, oops, sorry, 45."),
            "Change the timeout to 45 seconds."
        );
        assert_eq!(
            resolve_self_corrections("Send it to Bob. Oh no, sorry, Alice."),
            "Send it to Alice."
        );
        assert_eq!(
            resolve_self_corrections("Use the red button. Oh no, sorry, blue."),
            "Use the blue button."
        );
    }

    #[test]
    fn preserves_normal_prose() {
        assert_eq!(
            resolve_self_corrections("We saw a movie. Oh no, it was raining."),
            "We saw a movie. Oh no, it was raining."
        );
        assert_eq!(
            resolve_self_corrections("I'm sorry about the delay."),
            "I'm sorry about the delay."
        );
        assert_eq!(
            resolve_self_corrections("We are ready. Wait, did you lock the door?"),
            "We are ready. Wait, did you lock the door?"
        );
    }

    #[test]
    fn resolves_wait_self_correction_splices() {
        assert_eq!(
            resolve_self_corrections("I had a little lamb. Wait, I had a little cow."),
            "I had a little cow."
        );
        assert_eq!(
            resolve_self_corrections("Barry married a flu Harry, no wait, Barry had a blueberry."),
            "Barry had a blueberry."
        );
        assert_eq!(
            resolve_self_corrections("Barry married a flu Harry. Wait, Barry had a blueberry."),
            "Barry had a blueberry."
        );
    }
}
