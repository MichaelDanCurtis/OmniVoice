use std::collections::BTreeMap;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RouteTarget {
    LocalSimple,
    ToolAction,
    EscalateComplex,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ComplexityAssessment {
    pub target: RouteTarget,
    pub score: f32,
    pub reasons: Vec<String>,
    pub explicit_agent: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ParsedToolCall {
    pub name: String,
    pub arguments: BTreeMap<String, Value>,
}

/// Evaluates whether a spoken or written request should be handled directly by the local
/// 2B `LFM3-Audio` model or escalated to a heavier Frontier / ACP model (e.g., Claude / Codex).
pub fn assess_query_complexity(query: &str, has_active_context: bool) -> ComplexityAssessment {
    let trimmed = query.trim();
    let lower = trimmed.to_ascii_lowercase();
    let words: Vec<&str> = trimmed.split_whitespace().collect();
    let word_count = words.len();

    let mut score: f32 = 0.0;
    let mut reasons: Vec<String> = Vec::new();
    let mut explicit_agent: Option<String> = None;

    // 1. Explicit target/agent delegation cues always win immediately.
    let agent_markers = [
        ("ask claude", "claude"),
        ("use claude", "claude"),
        ("tell claude", "claude"),
        ("ask anthropic", "anthropic"),
        ("use anthropic", "anthropic"),
        ("ask opus", "anthropic"),
        ("ask sonnet", "anthropic"),
        ("ask codex", "codex"),
        ("use codex", "codex"),
        ("ask gemini", "gemini"),
        ("use gemini", "gemini"),
        ("tell gemini", "gemini"),
        ("ask kimi", "kimi"),
        ("use kimi", "kimi"),
        ("have kimi", "kimi"),
        ("ask glm", "glm"),
        ("use glm", "glm"),
        ("have glm", "glm"),
        ("ask ember", "ember"),
        ("hey ember", "ember"),
        ("ask frontier", "heavy"),
        ("use the big model", "heavy"),
        ("deep think", "heavy"),
    ];
    for (phrase, agent) in agent_markers {
        if lower.contains(phrase) {
            explicit_agent = Some(agent.to_string());
            score = (score + 0.95).min(1.0);
            reasons.push(format!("explicit agent directive ({phrase})"));
            break;
        }
    }

    // 2. Simple fast-local patterns reduce score if no complex indicators conflict.
    let simple_starters = [
        "what time is it",
        "what's the time",
        "what day is",
        "define ",
        "spell ",
        "how do you spell",
        "how do you say",
        "translate ",
        "what does ",
        "what is the capital of",
        "convert ",
        "thank you",
        "thanks",
        "hello",
        "hi ",
        "hey ",
        "good morning",
    ];
    let looks_simple_prefix = simple_starters.iter().any(|p| lower.starts_with(p));
    if looks_simple_prefix && word_count <= 18 {
        score -= 0.25;
        reasons.push("short factual/translation/conversational opener".to_string());
    }

    // 3. Multi-step / technical / architectural / debugging reasoning indicators.
    let complex_keywords: &[(&str, f32, &str)] = &[
        ("architecture", 0.45, "architecture design"),
        ("refactor", 0.45, "code refactoring"),
        ("debug", 0.45, "debugging request"),
        ("stack trace", 0.55, "stack trace analysis"),
        ("exception", 0.35, "error diagnosis"),
        ("algorithm", 0.40, "algorithmic reasoning"),
        ("tradeoff", 0.45, "tradeoff analysis"),
        ("trade-off", 0.45, "tradeoff analysis"),
        ("compare ", 0.30, "multi-option comparison"),
        ("pros and cons", 0.35, "comparative analysis"),
        ("step by step", 0.35, "multi-step reasoning"),
        ("step-by-step", 0.35, "multi-step reasoning"),
        ("design a ", 0.40, "system design"),
        ("write a script", 0.45, "code generation"),
        ("write a function", 0.40, "code generation"),
        ("implement ", 0.40, "implementation task"),
        ("proof", 0.50, "formal proof"),
        ("derive ", 0.45, "mathematical derivation"),
        ("research ", 0.45, "research synthesis"),
        ("analyze ", 0.40, "deep analysis"),
        ("analyse ", 0.40, "deep analysis"),
        ("critique ", 0.40, "critical review"),
        ("summarize this codebase", 0.55, "codebase synthesis"),
        ("in this repo", 0.50, "repo grounding"),
        ("search the web", 0.65, "live web search needed"),
        ("look online", 0.65, "live web lookup needed"),
        ("latest news", 0.65, "current events lookup"),
        ("right now", 0.25, "real-time context cue"),
        ("on my screen", 0.55, "screen visual context"),
        ("look at my screen", 0.60, "screen visual context"),
    ];
    for &(kw, weight, label) in complex_keywords {
        if lower.contains(kw) {
            score += weight;
            if !reasons.iter().any(|r| r == label) {
                reasons.push(label.to_string());
            }
        }
    }

    // 4. Causal "why" / "how would we" questions longer than a casual query.
    if (lower.starts_with("why ") || lower.contains(" why ") || lower.starts_with("how should we"))
        && word_count >= 12
    {
        score += 0.25;
        reasons.push("causal / strategic inquiry".to_string());
    }

    // 5. Length & structural density (code snippets, multiple clauses, long dictation prompt).
    if word_count >= 55 {
        score += 0.40;
        reasons.push(format!("long multi-part query ({word_count} words)"));
    } else if word_count >= 32 {
        score += 0.20;
        reasons.push(format!("medium-long query ({word_count} words)"));
    }

    if trimmed.contains("```") || trimmed.contains("::") || trimmed.contains("->") {
        score += 0.40;
        reasons.push("contains code/syntax tokens".to_string());
    }

    let question_marks = trimmed.matches('?').count();
    if question_marks >= 2 {
        score += 0.30;
        reasons.push("multiple nested questions".to_string());
    }

    if has_active_context && word_count >= 10 {
        score += 0.20;
        reasons.push("grounded in attached document/selection context".to_string());
    }

    let clamped = score.clamp(0.0, 1.0);
    let target = if explicit_agent.is_some() || clamped >= 0.45 {
        RouteTarget::EscalateComplex
    } else {
        RouteTarget::LocalSimple
    };

    if reasons.is_empty() {
        reasons.push(if target == RouteTarget::LocalSimple {
            "concise everyday query fits 2B local model".to_string()
        } else {
            "elevated complexity score".to_string()
        });
    }

    ComplexityAssessment {
        target,
        score: clamped,
        reasons,
        explicit_agent,
    }
}

/// Built-in escalation tool definition passed to LFM3-Audio during smart-router turns so the
/// 2B model can self-escalate complex/real-time questions directly from spoken audio.
pub fn builtin_escalation_tool_json() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "escalate_to_heavy_llm",
            "description": "Escalate the user's spoken request to the heavy frontier model (Claude / Codex / Gemini) when it requires deep reasoning, coding, debugging, live web search, screen/workspace inspection, multi-step planning, or knowledge beyond a quick factual answer.",
            "parameters": {
                "type": "object",
                "properties": {
                    "reason": {
                        "type": "string",
                        "description": "Short reason why escalation is needed."
                    },
                    "refined_query": {
                        "type": "string",
                        "description": "Clean, accurate transcription of the user's question to send to the heavy model."
                    }
                },
                "required": ["reason", "refined_query"]
            }
        }
    })
}

/// Built-in memory tool definitions allowing LFM3 to persist facts/preferences into SQLite.
pub fn builtin_remember_memory_tool_json() -> Value {
    json!({
        "type": "function",
        "function": {
            "name": "remember_memory",
            "description": "Save a persistent personal preference, project detail, person, or important fact to long-term SQLite memory when the user asks you to remember something or shares an enduring fact.",
            "parameters": {
                "type": "object",
                "properties": {
                    "content": {
                        "type": "string",
                        "description": "Concise, self-contained fact to remember."
                    },
                    "category": {
                        "type": "string",
                        "description": "One of: fact, preference, project, person."
                    },
                    "tags": {
                        "type": "array",
                        "items": { "type": "string" },
                        "description": "Short keywords for future recall."
                    }
                },
                "required": ["content"]
            }
        }
    })
}

/// Extracts an explicit "remember that <fact>" / "remember my <fact>" instruction if present.
pub fn extract_explicit_remember_fact(query: &str) -> Option<String> {
    let trimmed = query.trim();
    let lower = trimmed.to_ascii_lowercase();
    for prefix in [
        "remember that ",
        "remember this: ",
        "remember this ",
        "don't forget that ",
        "note that ",
    ] {
        if lower.starts_with(prefix) && trimmed.len() > prefix.len() + 3 {
            return Some(trimmed[prefix.len()..].trim().to_string());
        }
    }
    if lower.starts_with("remember my ") && trimmed.len() > 14 {
        return Some(trimmed["remember ".len()..].trim().to_string());
    }
    None
}

/// Parses LFM3 `<tool_call><function=name><parameter=k>val</parameter></function></tool_call>` blocks.
pub fn parse_lfm3_tool_calls(text: &str) -> (String, Vec<ParsedToolCall>) {
    static CALL_RE: std::sync::LazyLock<Regex> = std::sync::LazyLock::new(|| {
        Regex::new(r"(?s)<tool_call>\s*<function=([^>\n]+)>(.*?)</function>\s*</tool_call>")
            .expect("valid LFM3 tool_call regex")
    });
    static PARAM_RE: std::sync::LazyLock<Regex> = std::sync::LazyLock::new(|| {
        Regex::new(r"(?s)<parameter=([^>\n]+)>\n?(.*?)\n?</parameter>")
            .expect("valid LFM3 parameter regex")
    });

    let mut calls = Vec::new();
    for cap in CALL_RE.captures_iter(text) {
        let name = cap[1].trim().to_string();
        let body = &cap[2];
        let mut arguments = BTreeMap::new();
        for p_cap in PARAM_RE.captures_iter(body) {
            let key = p_cap[1].trim().to_string();
            let raw_val = p_cap[2].trim();
            let parsed = serde_json::from_str::<Value>(raw_val)
                .unwrap_or_else(|_| Value::String(raw_val.to_string()));
            arguments.insert(key, parsed);
        }
        calls.push(ParsedToolCall { name, arguments });
    }

    let stripped = CALL_RE.replace_all(text, "").trim().to_string();
    (stripped, calls)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn simple_questions_stay_local() {
        let a = assess_query_complexity("What is the capital of Spain?", false);
        assert_eq!(a.target, RouteTarget::LocalSimple);
        assert!(a.score < 0.45);

        let b = assess_query_complexity("How do you say good morning in Japanese?", false);
        assert_eq!(b.target, RouteTarget::LocalSimple);
    }

    #[test]
    fn complex_reasoning_and_coding_escalate() {
        let a = assess_query_complexity(
            "Can you debug this Swift actor deadlock and compare two architecture tradeoffs for the CoreAudio tap?",
            false,
        );
        assert_eq!(a.target, RouteTarget::EscalateComplex);
        assert!(a.score >= 0.45);

        let b = assess_query_complexity("Ask Claude to refactor the router module", false);
        assert_eq!(b.target, RouteTarget::EscalateComplex);
        assert_eq!(b.explicit_agent.as_deref(), Some("claude"));
    }

    #[test]
    fn parses_lfm3_tool_call_xml() {
        let raw = "Sure.\n<tool_call>\n<function=escalate_to_heavy_llm>\n<parameter=reason>\nRequires Rust lifetime debugging\n</parameter>\n<parameter=refined_query>\nWhy does this tokio channel deadlock?\n</parameter>\n</function>\n</tool_call>";
        let (clean, calls) = parse_lfm3_tool_calls(raw);
        assert_eq!(clean, "Sure.");
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].name, "escalate_to_heavy_llm");
        assert_eq!(
            calls[0].arguments.get("refined_query").and_then(|v| v.as_str()),
            Some("Why does this tokio channel deadlock?")
        );
    }
}
