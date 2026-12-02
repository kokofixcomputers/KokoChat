import Foundation

struct ModelCaps { var reasoning = false; var vision = false; var tools = false; var long = false }

/// What a model can do, worked out from its name (and from the server's own list when it says). Provider-independent on
/// purpose: the same id shows up on OpenRouter, Together, Groq and so on. Best-effort, following each vendor's public docs;
/// an unknown id gets no icons rather than a wrong one. Same rules as the web app.
func modelCaps(_ rawId: String, vision: Bool? = nil, reasoning: Bool? = nil, tools: Bool? = nil) -> ModelCaps {
    let id = (rawId.split(separator: "/").last.map(String.init) ?? rawId).split(separator: ":").first.map(String.init)?.lowercased() ?? rawId.lowercased()
    func t(_ p: String) -> Bool { id.range(of: p, options: .regularExpression) != nil }
    var c = ModelCaps()
    // OpenAI
    if t("^(o\\d|gpt-([5-9]|\\d{2,})|gpt-4|gpt-3|codex|chatgpt)") {
        if t("^(o\\d|gpt-([5-9]|\\d{2,})|codex)") && !t("chat-latest") { c.reasoning = true }
        if t("^(gpt-4o|gpt-4\\.1|gpt-4\\.5|gpt-4-turbo|gpt-4-vision|gpt-([5-9]|\\d{2,})|o1|o[34]|chatgpt-4o)") && !t("^o1-(mini|preview)") { c.vision = true }
        if !t("^(o1-mini|o1-preview|chatgpt|gpt-3\\.5-turbo-instruct)") && !t("(instruct|audio|realtime|transcribe|tts|image|search-preview)") { c.tools = true }
        if t("^gpt-4\\.1") { c.long = true }
    }
    if t("^gpt-oss") { c.reasoning = true; c.tools = true }
    // Cohere
    if t("^(command|c4ai|aya)") {
        if t("reasoning") { c.reasoning = true }
        if t("vision") { c.vision = true }
        if t("^command-(a|r)") && !t("(vision|translate)") { c.tools = true }
    }
    // Google
    if t("^(gemini|gemma)") {
        if t("^gemini-(2\\.5|3|4)") { c.reasoning = true }
        if t("^gemini") || t("^gemma-(3|4)") { c.vision = true }
        if t("^gemini") || t("^gemma-4") { c.tools = true }
        if t("^gemini-(1\\.5|2|3|4)") { c.long = true }
    }
    // Anthropic
    if t("^claude") {
        if t("claude-(3-7|(opus|sonnet|haiku)-[4-9])") { c.reasoning = true }
        if !t("claude-(2|instant)") { c.vision = true; c.tools = true }
    }
    // xAI
    if t("^grok") {
        if t("(grok-3-mini|grok-4|reasoning)") && !t("non-reasoning") { c.reasoning = true }
        if t("(grok-4|vision)") { c.vision = true }
        c.tools = true
    }
    // DeepSeek, Qwen, GLM, Mistral, Llama
    if t("^deepseek") { if t("(r1|reasoner|v3\\.[12])") { c.reasoning = true }; if t("(chat|reasoner|v3)") { c.tools = true } }
    if t("^(qwen|qwq|qvq)") { if t("(qwen3|qwq|qvq|thinking)") { c.reasoning = true }; if t("(vl|qvq)") { c.vision = true }; if t("^qwen(-|2\\.5|3)") { c.tools = true } }
    if t("^glm") { if t("glm-(4\\.[5-9]|[5-9])") { c.reasoning = true }; if t("glm-.*v") { c.vision = true }; if t("glm-4") { c.tools = true } }
    if t("^(mistral|ministral|magistral|open-mistral|codestral|pixtral|devstral)") {
        if t("magistral") { c.reasoning = true }
        if t("(pixtral|mistral-(medium|small)|mistral-large-(3|latest))") { c.vision = true }
        if t("(mistral-(large|medium|small)|codestral|ministral|devstral|magistral|pixtral-large|open-mistral-nemo)") { c.tools = true }
    }
    if t("llama-?(3\\.[1-3]|4)") { c.tools = true; if t("(llama-?3\\.2.*vision|llama-?4)") { c.vision = true }; if t("llama-?4-scout") { c.long = true } }
    // whatever the server's own list says
    if vision == true { c.vision = true }
    if reasoning == true { c.reasoning = true }
    if tools == true { c.tools = true }
    return c
}
