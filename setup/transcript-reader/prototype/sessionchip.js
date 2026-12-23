  // ---------------------------------------------------------------- the session chip (sessionchip.js, the reader page only)
  // build_prototype.fill_template pastes this file into the reader page's script. Which Claude account and which model the session in the message bar's box runs, in words
  // (README, "The session chip"). It only says: nothing here changes a session. Pure functions, so sessionchip.test.js runs them without a page.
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
    // A model id in short: claude-sonnet-5-5 is "Sonnet 5.5", claude-haiku-4-5-20251001 is "Haiku 4.5", claude-3-5-sonnet-20241022 is "Sonnet 3.5". An id this
    // does not know is shown as it is written.
    const FAMILY = { opus: "Opus", sonnet: "Sonnet", haiku: "Haiku", fable: "Fable" };
    function modelName(id) {
      if (!id) return "";
      const now = /^claude-(opus|sonnet|haiku|fable)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?(?:\[1m\])?$/.exec(id);
      if (now) return `${FAMILY[now[1]]} ${now[2]}${now[3] ? "." + now[3] : ""}`;
      const old = /^claude-(\d)(?:-(\d))?-(opus|sonnet|haiku)(?:-\d{8}|-latest)?$/.exec(id);
      if (old) return `${FAMILY[old[3]]} ${old[1]}${old[2] ? "." + old[2] : ""}`;
      return id;
    }
    const LAST_SEEN = "Last seen in the session log";
    // What the chip and its card say, or null when there is nothing to say. `runsOn` is what the build read from the session's log ({ folder, model }), `folder`
    // the config folder of the process in the live pane, `live` whether a pane runs the session now, `far` the other machine's name for a session of one.
    function view({ runsOn = null, folder = "", live = false, far = "" } = {}) {
      const where = (live && folder) || (runsOn && runsOn.folder) || "";
      const id = (runsOn && runsOn.model) || "";
      if (!where && !id) return null;
      const reply = id ? " The model is the one on its latest reply." : "";
      const source = !live ? LAST_SEEN : far ? `As ${far} reports it.${reply}` : folder ? `From the running process in the pane.${reply}` : `From the session log.${reply}`;
      return { account: accountName(where), folder: where, model: modelName(id), modelId: id, dim: !live, source };
    }
    // What the chip itself shows: on a narrow row (a phone's width) the model alone, or the account while no model is known.
    function parts(said, narrow) {
      return { account: narrow && said.model ? "" : said.account, model: said.model };
    }
    // The chip read aloud.
    function label(said) {
      const what = [said.account && `account ${said.account}`, said.model && `model ${said.model}`].filter(Boolean).join(", ");
      return `Session ${what}. ${said.dim ? LAST_SEEN : "Show details"}`;
    }
    return { accountName, modelName, view, parts, label };
  })();
