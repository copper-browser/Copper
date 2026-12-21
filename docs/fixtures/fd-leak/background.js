// The hosts run through `bench ext-worker` (docs/fixtures/fd-leak-e2e.py). That is the worker's host
// page, where Copper's shim isn't; what goes through the shim is asked of the worker here.
const script = (id) => ({ id, matches: ["https://fdleak.invalid/*"], js: ["content.js"] });
const { scripting } = chrome;
const ids = async () => (await scripting.getRegisteredContentScripts()).map((s) => s.id).sort().join(",") || "none";
const outcome = (p) => p.then(() => "ok", () => "error");
const jobs = {
  // Bitwarden's worker does the first two at every start.
  async swap(count) {
    for (let i = 0; i < count; i++) {
      await outcome(scripting.unregisterContentScripts({ ids: ["fixture"] }));
      await scripting.registerContentScripts([script("fixture")]);
      await scripting.updateContentScripts([script("fixture")]);
    }
    return count;
  },
  async rules() {
    const said = [await ids()];
    said.push(await outcome(scripting.unregisterContentScripts({ ids: ["nope"] })));
    await scripting.unregisterContentScripts();
    await scripting.unregisterContentScripts();
    said.push(await ids());
    await scripting.registerContentScripts([script("a"), script("b")]);
    said.push(await outcome((async () => scripting.unregisterContentScripts({ ids: "a" }))()), await ids());
    // Two at once: the second, for all of them, still takes what is left.
    await Promise.all([scripting.unregisterContentScripts({ ids: ["a"] }), scripting.unregisterContentScripts()]);
    said.push(await new Promise((r) => scripting.getRegisteredContentScripts((l) => r(l.length))));
    return said.join(" ");
  },
};
const channel = new BroadcastChannel("fdleak");
channel.onmessage = async ({ data }) => {
  if (!jobs[data.job]) return;
  channel.postMessage({ answer: await jobs[data.job](data.count).catch((e) => "failed: " + e.message) });
};
