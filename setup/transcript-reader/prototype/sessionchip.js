  // ---------------------------------------------------------------- the session chip (sessionchip.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script. What the session in the message bar's box runs, in words: the Claude account, the model
  // and its effort, how full its context is and how often it was rolled over (README, "The session chip"). It only says: nothing here changes a session. Pure
  // functions, so sessionchip.test.js runs them without a page. Whatever is not known is left out: it is never written as zero or guessed.
  const sessionChip = (() => {
    // The account a config folder belongs to, named as Conn's usage list names it (Sources/ConnCore/Usage/PlanUsageDecoder.swift `label`): the default ~/.claude is
    // "work", another folder is its suffix. A second folder that would also read "work" says its folder, so it is never taken for the default one.
    function accountName(folder) {
      if (!folder) return "";
      if (folder === "~/.claude") return "work";
      const base = String(folder).split("/").filter(Boolean).pop() || "";
      const value = /^\.claude[-_]/.test(base) ? base.slice(8) : base;
      const name = (!value || /^-+$/.test(value) ? "account" : value.replace(/-/g, " ")).slice(0, 24);
      return name === "work" ? `work (${base})` : name;
    }
    // A model id's name in full and in short: claude-sonnet-5-5 is "Sonnet 5.5" and "sonn5.5", claude-haiku-4-5-20251001 is "Haiku 4.5", claude-3-5-sonnet-20241022
    // is "Sonnet 3.5", a Codex gpt-5.6-luna is "GPT-5.6 Luna" and "luna5.6". An id this does not know is shown as it is written.
    const FAMILY = { opus: ["Opus", "opus"], sonnet: ["Sonnet", "sonn"], haiku: ["Haiku", "haiku"], fable: ["Fable", "fable"] };
    const claude = (family, major, minor) => {
      const [full, short] = FAMILY[family], version = `${major}${minor ? "." + minor : ""}`;
      return [`${full} ${version}`, `${short}${version}`];
    };
    function names(id) {
      if (!id) return ["", ""];
      const now = /^claude-(opus|sonnet|haiku|fable)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?(?:\[1m\])?$/.exec(id);
      if (now) return claude(now[1], now[2], now[3]);
      const old = /^claude-(\d)(?:-(\d))?-(opus|sonnet|haiku)(?:-\d{8}|-latest)?$/.exec(id);
      if (old) return claude(old[3], old[1], old[2]);
      const codex = /^gpt-(\d{1,2}(?:\.\d{1,2})?)-(luna|sol|terra)$/.exec(id);
      if (codex) return [`GPT-${codex[1]} ${codex[2][0].toUpperCase()}${codex[2].slice(1)}`, `${codex[2]}${codex[1]}`];
      return [id, id];
    }
    const modelName = (id) => names(id)[0];
    const shortName = (id) => names(id)[1];
    // A count of tokens in short: 640, 186k, 1M.
    function amount(n) {
      return n < 1000 ? String(n) : n < 999500 ? `${Math.round(n / 1000)}k` : `${Number((n / 1e6).toFixed(1))}M`;
    }
    const count = (value) => (Number.isSafeInteger(value) && value >= 0 ? value : null);
    const LAST_SEEN = "Last seen in the session log";
    // What the chip and its card say, or null when there is nothing to say. `runsOn` is what the build read from the session's log and from the Firstmate home that
    // supervises it ({ folder, model, effort, tokens, percent, window, rolls, summaries }), `folder` the config folder of the process in the live pane, `live` whether a
    // pane runs the session now, `far` the other machine's name for a session of one. `context` for a Claude session is the percentage its status line gives (`percent`, from the
    // home) and never tokens over a window, as the status line does not measure against the model's window. For a Codex session, which has no folder, it is the tokens over
    // the `window` its own log records. Without either it is the tokens in use, also when they are more than that window.
    // `rolls` and `summaries` are null while not known.
    function view({ runsOn = null, folder = "", live = false, far = "" } = {}) {
      const where = (live && folder) || (runsOn && runsOn.folder) || "";
      const id = (runsOn && runsOn.model) || "";
      if (!where && !id) return null;
      const effort = (runsOn && runsOn.effort) || "";
      const tokens = count(runsOn && runsOn.tokens), window = count(runsOn && runsOn.window);
      const percent = count(runsOn && runsOn.percent);
      const measured = Boolean(!where && percent === null && tokens && window && tokens <= window);
      const share = measured ? `${Math.round((tokens / window) * 100)}%` : percent === null ? "" : `${percent}%`;
      const used = tokens ? `${amount(tokens)}${measured ? ` of ${amount(window)}` : ""} tokens` : "";
      const asOf = ["model", effort && "effort", (share || tokens) && "context"].filter(Boolean);
      const reply = !id ? "" : asOf.length === 1 ? " The model is the one on its latest reply." : ` Model${asOf.length > 2 ? `, ${asOf[1]} and ${asOf[2]}` : ` and ${asOf[1]}`} are as of its latest reply.`;
      const source = !live ? LAST_SEEN : far ? `As ${far} reports it.${reply}` : folder ? `From the running process in the pane.${reply}` : `From the session log.${reply}`;
      return {
        account: accountName(where), folder: where, model: modelName(id), short: shortName(id), modelId: id, effort,
        context: share || (tokens ? amount(tokens) : ""),
        contextText: [share, used].filter(Boolean).join(" · "), contextNote: measured ? "tokens over the window its log records" : share ? "as Claude's status line shows it" : "",
        rolls: count(runsOn && runsOn.rolls), summaries: count(runsOn && runsOn.summaries), dim: !live, source,
      };
    }
    // What the chip itself shows: the account, the model in short, and after them effort, context and roll-overs. On a narrow row (a phone's width) the model and the
    // context alone, or the account while no model is known.
    function parts(said, narrow) {
      if (narrow) return { account: said.model ? "" : said.account, model: said.short, more: said.model ? said.context : "" };
      return { account: said.account, model: said.short, more: [said.effort, said.context, said.rolls === null ? "" : `↻ ${said.rolls}`].filter(Boolean).join(" · ") };
    }
    // The chip read aloud.
    function label(said) {
      const what = [said.account && `account ${said.account}`, said.model && `model ${said.model}`, said.effort && `effort ${said.effort}`, said.context && `context ${said.context}${said.context.endsWith("%") ? "" : " tokens"}`,
        said.rolls !== null && `${said.rolls} roll-over${said.rolls === 1 ? "" : "s"}`].filter(Boolean).join(", ");
      return `Session ${what}. ${said.dim ? LAST_SEEN : "Show details"}`;
    }
    return { accountName, modelName, shortName, view, parts, label };
  })();
