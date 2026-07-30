/*
 * Read only the front Codex window through macOS Accessibility.
 * Run with: osascript -l JavaScript active_codex_context_mac.js
 */

function safely(callback, fallback) {
    try {
        return callback();
    } catch (_error) {
        return fallback;
    }
}

function run() {
    const systemEvents = Application("System Events");
    const processNames = ["Codex", "ChatGPT"];
    let codexProcess = null;

    for (const processName of processNames) {
        const candidate = systemEvents.applicationProcesses.byName(processName);
        if (safely(() => candidate.exists(), false)) {
            codexProcess = candidate;
            if (safely(() => candidate.frontmost(), false)) {
                break;
            }
        }
    }

    const result = {
        windowPresent: false,
        modelLabel: null,
        observedAt: Date.now() / 1000,
    };
    if (codexProcess === null) {
        return JSON.stringify(result);
    }

    const windows = safely(() => codexProcess.windows(), []);
    if (windows.length === 0) {
        return JSON.stringify(result);
    }
    const frontWindow = windows[0];
    result.windowPresent = true;

    const elements = safely(() => frontWindow.entireContents(), []);
    let modelScore = -Infinity;

    for (const element of elements) {
        const role = safely(() => element.role(), "");
        const name = String(safely(() => element.name(), "") || "").trim();
        const position = safely(() => element.position(), [0, 0]);
        const y = Number(position[1] || 0);

        if (
            role === "AXButton" &&
            name &&
            /(?:\b5\.\d+\b|\bsol\b|\bterra\b|\bluna\b|\bspark\b|\bcodex\b)/i.test(name)
        ) {
            const namedModelBonus = /\b(sol|terra|luna|spark)\b/i.test(name) ? 10000 : 0;
            const score = y + namedModelBonus;
            if (score > modelScore) {
                modelScore = score;
                result.modelLabel = name;
            }
        }
    }

    return JSON.stringify(result);
}
