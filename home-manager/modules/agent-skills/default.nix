{
  agents,
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.agents;
  skillDirs = [
    ".claude/skills"
    ".agents/skills"
    ".gemini/antigravity-cli/skills"
  ];
  own = lib.attrNames (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../../../agents/skills)
  );
  # flyer-carousel's renderer (scripts/render.mjs) loads Playwright, pngjs,
  # pdf-lib and fflate from a node_modules folder above it. Claude Code runs the
  # plugin's copy under ~/.claude/plugins/cache/, so Node finds them in
  # ~/.claude/plugins/node_modules; the other agents' copy carries its own link.
  flyerCarouselModules = pkgs.importNpmLock.buildNodeModules {
    npmRoot = "${inputs.skills-flyer-carousel}/skills/flyer-carousel";
    inherit (pkgs) nodejs;
  };
  matt = path: {
    src = inputs.skills-mattpocock;
    inherit path;
  };
  upstream = {
    herdr = {
      src = inputs.skills-herdr;
      path = "skills/herdr";
    };
    ub-mode.src = inputs.skills-ub-mode;
    improve = {
      src = inputs.skills-improve;
      path = "skills/improve";
    };
    ce-debug = {
      src = inputs.skills-compound-engineering;
      path = "skills/ce-debug";
    };
    ce-optimize = {
      src = inputs.skills-compound-engineering;
      path = "skills/ce-optimize";
    };
    ce-work = {
      src = inputs.skills-compound-engineering;
      path = "skills/ce-work";
    };
    stop-slop.src = inputs.skills-stop-slop;
    humanizer.src = inputs.skills-humanizer;
    clonedeps = {
      src = inputs.skills-oh-my-opencode-slim;
      path = "src/skills/clonedeps";
    };
    security-audit = {
      src = inputs.skills-security-audit;
      path = "skills/security-audit";
    };
    gh-stack = {
      src = inputs.skills-gh-stack;
      path = "skills/gh-stack";
    };
    archify = {
      src = inputs.skills-archify;
      path = "archify";
    };
    flyer-carousel = {
      src = inputs.skills-flyer-carousel;
      path = "skills/flyer-carousel";
      plugin = true;
      postPatch = "ln -s ${flyerCarouselModules}/node_modules node_modules";
    };
    impeccable = {
      src = inputs.skills-impeccable;
      path = ".agents/skills/impeccable";
      plugin = true;
    };
    avoid-ai-writing = {
      src = inputs.skills-avoid-ai-writing;
      path = "skills/avoid-ai-writing";
    };
    grill-for-unknowns = {
      src = inputs.skills-grill-for-unknowns;
      path = "plugins/grill-for-unknowns";
    };
    untangle-codebase = {
      src = inputs.skills-caldoai;
      path = "skills/untangle-codebase";
    };
    diagram-design = {
      src = inputs.skills-diagram-design;
      path = "skills/diagram-design";
      plugin = true;
    };
    modern-web-guidance = {
      src = inputs.skills-modern-web-guidance;
      path = "skills/modern-web-guidance";
      plugin = true;
    };
    chrome-extensions = {
      src = inputs.skills-modern-web-guidance;
      path = "skills/chrome-extensions";
      plugin = true;
    };
    gemini-frontend-design = {
      src = inputs.skills-demolab;
      path = "skills/gemini-frontend-design";
    };
    refero-design = {
      src = inputs.skills-refero;
      path = "skills/refero-design";
    };
    modern-seo = {
      src = inputs.skills-modern-seo;
      path = "skills/modern-seo";
    };
    merge-risk = {
      src = inputs.skills-warpdotdev;
      path = ".agents/skills/merge-risk";
    };
    codebase-design = matt "skills/engineering/codebase-design";
    diagnosing-bugs = matt "skills/engineering/diagnosing-bugs";
    domain-modeling = matt "skills/engineering/domain-modeling";
    grill-with-docs = matt "skills/engineering/grill-with-docs";
    implement-spec = matt "skills/engineering/implement-spec";
    improve-codebase-architecture = matt "skills/engineering/improve-codebase-architecture";
    research = matt "skills/engineering/research";
    standards-spec-review = matt "skills/engineering/code-review";
    to-spec = matt "skills/engineering/to-spec";
    to-tickets = matt "skills/engineering/to-tickets";
    grill-me = matt "skills/productivity/grill-me";
    handoff = matt "skills/productivity/handoff";
  };
  impeccableAgents = "${inputs.skills-impeccable}/.agents/skills/impeccable/agents";
  patched = map (lib.removeSuffix ".patch") (lib.attrNames (builtins.readDir ./patches));
  build =
    name: skill:
    pkgs.applyPatches {
      name = "skill-${name}";
      src = if skill ? path then "${skill.src}/${skill.path}" else skill.src;
      patches = lib.optional (lib.elem name patched) (./patches + "/${name}.patch");
      patchFlags = [
        "-p1"
        "-F0"
      ];
      postPatch = ''
        if grep -qx '  allow_implicit_invocation: false' agents/openai.yaml 2>/dev/null \
          && ! grep -q '^disable-model-invocation:' SKILL.md; then
          [ "$(head -n 1 SKILL.md)" = --- ]
          sed -i '1a disable-model-invocation: true' SKILL.md
          [ "$(sed -n 2p SKILL.md)" = 'disable-model-invocation: true' ]
        fi
      ''
      + skill.postPatch or "";
    };
  built = lib.mapAttrs build upstream;
  coreSkill = pkgs.runCommand "herdr-core-skill" { } ''
    mkdir -p $out
    cat > $out/SKILL.md <<'MANUAL'
    ---
    name: herdr
    description: Control Herdr Core terminals with hc. Use to start, brief, wait for and stop agents and long-running programs in persistent terminals, on this machine or another, and when asked to inspect or control a terminal.
    ---

    Use `claude-tools agent start NAME --cwd DIR` for managed personal agents.
    Give automated launches `--background`. Follow them with `claude-tools agent watch`.
    Use `claude-tools agent stop NAME` to check the foreground and end an owned agent.
    Select a named Core with `HC_SESSION`. Never send a prompt twice when delivery is uncertain.

    MANUAL
    ${agents.herdr-core}/bin/hc --skill >> $out/SKILL.md
  '';
  installedSkill = name: if name == "herdr" then coreSkill else "${cfg.upstreamSkills}/${name}";
  dirsFor = skill: if skill.plugin or false then lib.remove ".claude/skills" skillDirs else skillDirs;
  links =
    dirs: source: name:
    map (dir: {
      name = "${dir}/${name}";
      value = {
        inherit source;
        force = true;
      };
    }) dirs;
  codexAgent = file: {
    name = ".codex/agents/${file}";
    value = {
      source = "${impeccableAgents}/${file}";
      force = true;
    };
  };
in
{
  options.oruc.agents.claudeSkills = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    description = "Every skill that ~/.claude/skills links, own ones included, as store paths, for a user that cannot read the checkout (machines/devbox/run-user-agent-files.nix).";
  };

  options.oruc.agents.upstreamSkills = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    description = "Every upstream skill with its patch applied; the skill links and the patches check in ci/patches.nix read it.";
  };

  config = {
    assertions = [
      {
        assertion = lib.subtractLists (lib.attrNames upstream) patched == [ ];
        message = "agent-skills: patches/ holds a patch for a skill that is not an upstream copy: ${toString (lib.subtractLists (lib.attrNames upstream) patched)}";
      }
      {
        assertion = lib.intersectLists own (lib.attrNames upstream) == [ ];
        message = "agent-skills: agents/skills and the upstream copies both hold ${toString (lib.intersectLists own (lib.attrNames upstream))}";
      }
    ];
    oruc.agents.upstreamSkills = pkgs.linkFarm "agent-skills" built;
    oruc.agents.claudeSkills = pkgs.linkFarm "claude-skills" (
      map (name: {
        inherit name;
        path = ../../../agents/skills + "/${name}";
      }) own
      ++ lib.mapAttrsToList (name: _: {
        inherit name;
        path = installedSkill name;
      }) (lib.filterAttrs (_: skill: lib.elem ".claude/skills" (dirsFor skill)) upstream)
    );
    home.sessionVariables = {
      ARCHIFY_UPDATE_CHECK_DISABLED = "1";
      # The flyer-carousel renderer launches this Chromium, so it keeps working
      # when the skill's Playwright and nixpkgs' Playwright browsers differ.
      CHROMIUM_PATH = lib.getExe pkgs.chromium;
    };
    home.packages = [
      inputs.nodepkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.nodejs_26
      # Skills crop, resize and compare images with magick (make-video, image reviews).
      pkgs.imagemagick
    ];
    home.file = {
      ".claude/plugins/node_modules".source = "${flyerCarouselModules}/node_modules";
    }
    // lib.listToAttrs (
      lib.concatMap (
        name:
        links skillDirs (config.lib.file.mkOutOfStoreSymlink "${cfg.checkout}/agents/skills/${name}") name
      ) own
      ++ lib.concatLists (
        lib.mapAttrsToList (name: skill: links (dirsFor skill) (installedSkill name) name) upstream
      )
      ++ map codexAgent (
        lib.filter (lib.hasSuffix ".toml") (lib.attrNames (builtins.readDir impeccableAgents))
      )
    );
  };
}
