import Foundation

/// Installs the zsh integration (a ZDOTDIR shim) and builds the shell environment.
///
/// The shim's .zshenv restores the user's ZDOTDIR and sources their own .zshenv, so the
/// user's .zprofile/.zshrc load exactly as usual. Chell's hooks install themselves at the
/// first prompt, after the user's configuration, and step aside for plugins that already
/// provide the same feature (zsh-syntax-highlighting, zsh-autosuggestions).
enum ShellIntegration {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Chell/zsh", isDirectory: true)
    }

    static func install() {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        write(zshenv, to: dir.appendingPathComponent(".zshenv"))
        write(integration, to: dir.appendingPathComponent("chell.zsh"))
    }

    private static func write(_ s: String, to url: URL) {
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == s { return }
        try? s.write(to: url, atomically: true, encoding: .utf8)
    }

    static var userShell: String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if s.hasSuffix("zsh"), FileManager.default.isExecutableFile(atPath: s) { return s }
        }
        return "/bin/zsh"
    }

    static func environment(settings: AppSettings) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Drop variables that describe the launching environment rather than the user's.
        for k in ["TERM_SESSION_ID", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID",
                  "XPC_SERVICE_NAME", "__CFBundleIdentifier", "CHELL_USER_ZDOTDIR", "OLDPWD"] {
            env[k] = nil
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Chell"
        env["TERM_PROGRAM_VERSION"] = AppInfo.version
        if env["LANG"] == nil { env["LANG"] = Locale.current.identifier.replacingOccurrences(of: "-", with: "_") + ".UTF-8" }
        if env["LANG"]?.hasSuffix(".UTF-8") != true { env["LANG"] = "en_US.UTF-8" }
        if let home = env["HOME"] ?? NSHomeDirectory() as String? { env["HOME"] = home }
        if let pw = getpwuid(getuid()) {
            env["USER"] = String(cString: pw.pointee.pw_name)
            env["LOGNAME"] = env["USER"]
        }
        env["SHELL"] = userShell
        if settings.shellIntegration {
            if let z = env["ZDOTDIR"] { env["CHELL_USER_ZDOTDIR"] = z }
            env["ZDOTDIR"] = directory.path
            env["CHELL_INTEGRATION_DIR"] = directory.path
            env["CHELL_SYNTAX_HIGHLIGHT"] = settings.syntaxHighlighting ? "1" : "0"
            env["CHELL_AUTOSUGGEST"] = settings.autosuggestions ? "1" : "0"
        }
        return env
    }

    // MARK: - Scripts

    static let zshenv = #"""
    # Chell shell integration bootstrap. Restores your ZDOTDIR, then loads your own .zshenv.
    if [[ -n "${CHELL_USER_ZDOTDIR-}" ]]; then
      ZDOTDIR=$CHELL_USER_ZDOTDIR
    else
      builtin unset ZDOTDIR
    fi
    builtin unset CHELL_USER_ZDOTDIR
    {
      builtin typeset _chell_file=${ZDOTDIR-$HOME}/.zshenv
      [[ -r $_chell_file ]] && builtin source -- $_chell_file
    } always {
      if [[ -o interactive && -r "${CHELL_INTEGRATION_DIR-}/chell.zsh" ]]; then
        builtin source -- "$CHELL_INTEGRATION_DIR/chell.zsh"
      fi
      builtin unset _chell_file
    }
    """#

    static let integration = #"""
    # Chell zsh integration: prompt marks, cwd/title reporting, completion and history
    # defaults, syntax highlighting and history autosuggestions.
    [[ -n ${_CHELL_LOADED-} ]] && return
    typeset -g _CHELL_LOADED=1
    zmodload zsh/parameter 2>/dev/null
    autoload -Uz add-zsh-hook add-zle-hook-widget

    typeset -g _chell_running=

    _chell_report_cwd() {
      emulate -L zsh
      local LC_ALL=C s=$PWD out= ch hex i
      for (( i = 1; i <= ${#s}; i++ )); do
        ch=${s[i]}
        if [[ $ch == [a-zA-Z0-9/._~-] ]]; then out+=$ch; else builtin printf -v hex '%%%02X' "'$ch"; out+=$hex; fi
      done
      builtin printf '\e]7;file://%s%s\a' "${HOST}" "$out"
    }

    _chell_precmd() {
      local ret=$?
      if [[ -n $_chell_running ]]; then
        builtin printf '\e]133;D;%d\a' $ret
      fi
      _chell_running=
      _chell_report_cwd
      builtin print -Pn '\e]2;%~\a'
      builtin printf '\e]133;A\a'
    }

    _chell_preexec() {
      _chell_running=1
      local cmd=${1//[[:cntrl:]]/ }
      builtin printf '\e]133;C\a\e]1337;ChellCommand=%s\a' "${cmd[1,500]}"
      builtin printf '\e]2;%s\a' "${cmd[1,80]}"
    }

    add-zsh-hook precmd _chell_precmd
    add-zsh-hook preexec _chell_preexec

    # ---------------------------------------------------------------- syntax highlighting
    typeset -gA CHELL_HL
    : ${CHELL_HL[command]:=fg=green}     ${CHELL_HL[builtin]:=fg=green}
    : ${CHELL_HL[alias]:=fg=green}       ${CHELL_HL[function]:=fg=green}
    : ${CHELL_HL[reserved]:=fg=magenta}  ${CHELL_HL[precommand]:=fg=green,underline}
    : ${CHELL_HL[unknown]:=fg=red,bold}  ${CHELL_HL[option]:=fg=cyan}
    : ${CHELL_HL[string]:=fg=yellow}     ${CHELL_HL[variable]:=fg=blue}
    : ${CHELL_HL[path]:=underline}       ${CHELL_HL[comment]:=fg=8}
    : ${CHELL_HL[operator]:=fg=magenta}  ${CHELL_HL[assign]:=fg=blue}
    : ${CHELL_HL[suggestion]:=fg=8}
    typeset -g _chell_hl_buf=$'\0'

    _chell_style_word() {
      # $1 = raw word, $2 = 1 when in command position. Sets REPLY (style) and _chell_cmdpos.
      local w=$1 q=${(Q)1}
      REPLY=
      if (( $2 )); then
        if [[ $w == [A-Za-z_][A-Za-z0-9_]#=* ]]; then REPLY=$CHELL_HL[assign]; return; fi
        if (( $+reswords[$w] )); then REPLY=$CHELL_HL[reserved]; return; fi
        case $q in
          sudo|doas|nohup|time|exec|command|builtin|noglob|nocorrect|env|nice|caffeinate|xargs)
            REPLY=$CHELL_HL[precommand]; return ;;
        esac
        _chell_cmdpos=0
        if (( $+aliases[$q] )); then REPLY=$CHELL_HL[alias]
        elif (( $+functions[$q] )); then REPLY=$CHELL_HL[function]
        elif (( $+builtins[$q] )); then REPLY=$CHELL_HL[builtin]
        elif (( $+commands[$q] )); then REPLY=$CHELL_HL[command]
        elif [[ $q == */* && -x ${q/#\~/$HOME} && ! -d ${q/#\~/$HOME} ]]; then REPLY=$CHELL_HL[command]
        elif [[ -o autocd && -d ${q/#\~/$HOME} ]]; then REPLY=$CHELL_HL[path]
        else REPLY=$CHELL_HL[unknown]
        fi
        return
      fi
      case $w in
        -*) REPLY=$CHELL_HL[option] ;;
        \"*|\'*|\$\'*) REPLY=$CHELL_HL[string] ;;
        \$*) REPLY=$CHELL_HL[variable] ;;
        '#'*) REPLY=$CHELL_HL[comment] ;;
        *) [[ -e ${q/#\~/$HOME} ]] && REPLY=$CHELL_HL[path] ;;
      esac
    }

    _chell_highlight() {
      emulate -L zsh
      setopt extendedglob
      [[ $BUFFER == $_chell_hl_buf ]] && return
      _chell_hl_buf=$BUFFER
      region_highlight=( ${region_highlight:#*memo=chell} )
      local buf=$BUFFER
      [[ -z $buf || ${#buf} -gt 4000 ]] && return
      local -a words
      words=( ${(Z+c+)buf} )
      local w rest pre style
      local -i pos=0 start end
      local -i _chell_cmdpos=1
      for w in $words; do
        rest=${buf:$pos}
        pre=${rest%%"$w"*}
        [[ $pre == $rest ]] && break
        start=$(( pos + ${#pre} ))
        end=$(( start + ${#w} ))
        pos=$end
        case $w in
          '|'|'||'|'&&'|';'|'&'|'|&'|'&|'|'&!'|$'\n'|'('|')'|'{'|'}'|';;'|'!')
            style=$CHELL_HL[operator]; _chell_cmdpos=1 ;;
          *'>'|'<'*|'>>'|'2>'*|'&>'*)
            style=$CHELL_HL[operator] ;;
          *)
            _chell_style_word "$w" $_chell_cmdpos
            style=$REPLY ;;
        esac
        [[ -n $style ]] && region_highlight+=( "$start $end $style memo=chell" )
      done
    }

    # ---------------------------------------------------------------- autosuggestions
    typeset -g _chell_sugg_buf=$'\0'

    _chell_suggest() {
      emulate -L zsh
      if [[ -z $BUFFER || $CURSOR -ne ${#BUFFER} || $BUFFER == *$'\n'* ]]; then
        POSTDISPLAY=
        region_highlight=( ${region_highlight:#*memo=chellsugg} )
        _chell_sugg_buf=$'\0'
        return
      fi
      [[ $BUFFER == $_chell_sugg_buf ]] && return
      _chell_sugg_buf=$BUFFER
      region_highlight=( ${region_highlight:#*memo=chellsugg} )
      local match=${history[(r)${(b)BUFFER}*]}
      if [[ -n $match && $match != $BUFFER && $match != *$'\n'* ]]; then
        POSTDISPLAY=${match#$BUFFER}
        region_highlight+=( "${#BUFFER} $(( ${#BUFFER} + ${#POSTDISPLAY} )) $CHELL_HL[suggestion] memo=chellsugg" )
      else
        POSTDISPLAY=
      fi
    }

    _chell_accept_suggestion() {
      if [[ -n $POSTDISPLAY && $CURSOR -eq ${#BUFFER} ]]; then
        BUFFER+=$POSTDISPLAY
        POSTDISPLAY=
        CURSOR=${#BUFFER}
      else
        zle .forward-char
      fi
    }

    _chell_accept_suggestion_eol() {
      if [[ -n $POSTDISPLAY && $CURSOR -eq ${#BUFFER} ]]; then
        BUFFER+=$POSTDISPLAY; POSTDISPLAY=; CURSOR=${#BUFFER}
      else
        zle .end-of-line
      fi
    }

    _chell_accept_word() {
      if [[ -n $POSTDISPLAY && $CURSOR -eq ${#BUFFER} ]]; then
        local word=${(M)POSTDISPLAY##[[:space:]]#[^[:space:]]#}
        BUFFER+=$word; POSTDISPLAY=${POSTDISPLAY#$word}; CURSOR=${#BUFFER}
      else
        zle .forward-word
      fi
    }

    # ---------------------------------------------------------------- ZLE hooks
    typeset -g _chell_hl_on=0 _chell_sugg_on=0

    _chell_line_init() { builtin printf '\e]133;B\a' }

    _chell_pre_redraw() {
      (( _chell_hl_on )) && _chell_highlight
      (( _chell_sugg_on )) && _chell_suggest
    }

    _chell_line_finish() {
      if (( _chell_sugg_on )) && [[ -n $POSTDISPLAY ]]; then
        POSTDISPLAY=
        region_highlight=( ${region_highlight:#*memo=chellsugg} )
        zle -R
      fi
      _chell_hl_buf=$'\0'; _chell_sugg_buf=$'\0'
    }

    _chell_deferred_init() {
      add-zsh-hook -d precmd _chell_deferred_init
      emulate -L zsh

      # History: keep it if configured, otherwise use sensible persistent defaults.
      [[ -z ${HISTFILE-} ]] && HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history
      if (( ${SAVEHIST:-0} < 1000 )); then
        SAVEHIST=50000
        (( ${HISTSIZE:-0} < 50000 )) && HISTSIZE=50000
        setopt inc_append_history hist_ignore_dups hist_reduce_blanks extended_history
      fi

      # Completion: initialise compinit if the user's config has not.
      if (( ! $+functions[compdef] )); then
        local cache=${XDG_CACHE_HOME:-$HOME/.cache}/chell
        [[ -d $cache ]] || command mkdir -p -- $cache
        autoload -Uz compinit && compinit -i -d $cache/zcompdump
        zstyle ':completion:*' menu select
        zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*'
        zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
        zstyle ':completion:*:descriptions' format '%F{8}%d%f'
        zstyle ':completion:*' group-name ''
      fi

      add-zle-hook-widget line-init _chell_line_init

      if [[ ${CHELL_SYNTAX_HIGHLIGHT:-1} == 1 ]] && (( ! $+functions[_zsh_highlight] )); then
        _chell_hl_on=1
      fi
      if [[ ${CHELL_AUTOSUGGEST:-1} == 1 ]] && (( ! $+functions[_zsh_autosuggest_start] )); then
        _chell_sugg_on=1
        zle -N _chell_accept_suggestion
        zle -N _chell_accept_suggestion_eol
        zle -N _chell_accept_word
        local km
        for km in emacs viins; do
          bindkey -M $km '^[[C' _chell_accept_suggestion
          bindkey -M $km '^[OC' _chell_accept_suggestion
          bindkey -M $km '^E' _chell_accept_suggestion_eol
          bindkey -M $km '^[f' _chell_accept_word
          bindkey -M $km '^[[1;3C' _chell_accept_word
        done
      fi
      if (( _chell_hl_on || _chell_sugg_on )); then
        add-zle-hook-widget line-pre-redraw _chell_pre_redraw
        add-zle-hook-widget line-finish _chell_line_finish
      fi
    }
    add-zsh-hook precmd _chell_deferred_init
    """#
}
