# Terminal & multiplexer backend detection, split lifecycle, and public watcher controls.

const _backend_override = Ref{Symbol}(:auto)

"""
    detect_backend(preferred::Symbol = :auto) -> Symbol

Detect the active terminal multiplexer or terminal emulator backend (`:rex`, `:zellij`,
`:tmux`, `:kitty`, `:ghostty`, or `:standalone`).
"""
function detect_backend(preferred::Symbol = :auto)::Symbol
    preferred != :auto && return preferred
    _backend_override[] != :auto && return _backend_override[]

    env_b = strip(lowercase(get(ENV, "JEMACH_BACKEND", "")))
    !isempty(env_b) && env_b != "auto" && return Symbol(env_b)

    if haskey(ENV, "REX_SESSION") || haskey(ENV, "REX") || haskey(ENV, "REX_PANE_ID") ||
            haskey(ENV, "REX_SOCKET") || haskey(ENV, "GHOSTTY_REX")
        return :rex
    elseif haskey(ENV, "ZELLIJ") || haskey(ENV, "ZELLIJ_SESSION_NAME") || haskey(ENV, "ZELLIJ_PANE_ID")
        return :zellij
    elseif haskey(ENV, "TMUX") && !isempty(ENV["TMUX"])
        return :tmux
    end

    term = lowercase(get(ENV, "TERM", ""))
    term_prog = lowercase(get(ENV, "TERM_PROGRAM", ""))
    if haskey(ENV, "KITTY_WINDOW_ID") || haskey(ENV, "KITTY_PID") || term == "xterm-kitty"
        return :kitty
    elseif term_prog == "ghostty" || haskey(ENV, "GHOSTTY_RESOURCES_DIR") ||
            haskey(ENV, "GHOSTTY_BIN_DIR") || term == "xterm-ghostty"
        return :ghostty
    end
    return :standalone
end

"""
    terminal_info() -> Dict{Symbol, Any}

Return diagnostic details about the detected terminal and multiplexer environment.
"""
function terminal_info()::Dict{Symbol, Any}
    return Dict{Symbol, Any}(
        :backend => detect_backend(),
        :term => get(ENV, "TERM", ""),
        :term_program => get(ENV, "TERM_PROGRAM", ""),
        :tmux => haskey(ENV, "TMUX"),
        :zellij => haskey(ENV, "ZELLIJ") || haskey(ENV, "ZELLIJ_SESSION_NAME"),
        :kitty => haskey(ENV, "KITTY_WINDOW_ID") || get(ENV, "TERM", "") == "xterm-kitty",
        :kitty_listen_on => get(ENV, "KITTY_LISTEN_ON", ""),
        :ghostty => lowercase(get(ENV, "TERM_PROGRAM", "")) == "ghostty" || haskey(ENV, "GHOSTTY_RESOURCES_DIR"),
        :rex => haskey(ENV, "REX_SESSION") || haskey(ENV, "REX") || haskey(ENV, "GHOSTTY_REX"),
        :socket_path => SOCKET_PATH[],
        :state_file => STATE_FILE[],
        :session_dir => _session_dir[],
        :native_accelerator => _native_accelerator_info(),
    )
end

function _expand_split_template(tpl::AbstractString, width::Int, proj_dir::String, sock::String, st_file::String, tui_script::String)::String
    return replace(
        tpl,
        "{width}" => string(width),
        "{cwd}" => proj_dir,
        "{socket}" => sock,
        "{state}" => st_file,
        "{proj}" => proj_dir,
        "{tui_script}" => tui_script,
    )
end

function _tui_luajit_cmd(tui_script::String, target_arg::String, sock::String, st_file::String)::Cmd
    return `luajit $tui_script $target_arg $sock $st_file`
end

function _tui_env_cmd(tui_script::String, target_arg::String, proj_dir::String, sock::String, st_file::String, backend::Symbol)::Cmd
    b_str = string(backend)
    return `env JEMACH_SOCKET=$sock JEMACH_STATE=$st_file JEMACH_PROJ=$proj_dir JEMACH_BACKEND=$b_str luajit $tui_script $target_arg $sock $st_file`
end

_spawn_detached(cmd) = run(pipeline(cmd; stdin = devnull, stdout = devnull, stderr = devnull); wait = false)

function _close_tui_pane()
    backend = _tui_backend_ref[] != :none ? _tui_backend_ref[] : detect_backend()

    if !isnothing(_tui_proc_ref[])
        try
            process_running(_tui_proc_ref[]) && kill(_tui_proc_ref[])
        catch
        end
        _tui_proc_ref[] = nothing
    end

    if backend == :tmux
        if !isempty(_tui_pane_ref[])
            try
                run(pipeline(`tmux kill-pane -t $(_tui_pane_ref[])`, devnull))
            catch
            end
            _tui_pane_ref[] = ""
        end
    elseif backend == :zellij
        # Zellij panes launched with `--close-on-exit` terminate automatically when the socket stops
        _tui_pane_ref[] = ""
    elseif backend == :kitty && !isempty(_tui_pane_ref[])
        try
            run(pipeline(`kitten @ close-window --match id:$(_tui_pane_ref[])`, devnull))
        catch
        end
        _tui_pane_ref[] = ""
    elseif backend == :rex && !isempty(_tui_pane_ref[])
        rex_bin = get(ENV, "JEMACH_REX_BIN", "rex")
        try
            if haskey(ENV, "JEMACH_REX_CLOSE_CMD")
                cmd_str = replace(ENV["JEMACH_REX_CLOSE_CMD"], "{pane}" => _tui_pane_ref[])
                run(pipeline(`sh -c $cmd_str`, devnull))
            else
                run(pipeline(`$rex_bin kill-pane -t $(_tui_pane_ref[])`, devnull))
            end
        catch
        end
        _tui_pane_ref[] = ""
    end
    return _tui_backend_ref[] = :none
end

function _open_tui_pane(; backend::Symbol = detect_backend(), width::Int = 65)
    tui_script = normpath(joinpath(@__DIR__, "..", "scripts", "jl_tui.lua"))
    proj_dir = _get_project_dir()
    sock = SOCKET_PATH[]
    st_file = STATE_FILE[]

    if isnothing(Sys.which("luajit"))
        @warn "luajit not found in PATH — cannot launch jEMach TUI automatically."
        return nothing
    end

    if _has_active_tui_clients() || (!isempty(_tui_pane_ref[]) && _is_tui_open())
        println("🚀 jEMach TUI is already active ($backend)")
        return nothing
    end

    # A launcher can outlive its window (or exit before it connects). Once a
    # TUI has connected, its socket is a more reliable indication of its state.
    _tui_connected_ref[] = false

    if haskey(ENV, "JEMACH_SPLIT_CMD") && !isempty(strip(ENV["JEMACH_SPLIT_CMD"]))
        cmd_str = _expand_split_template(ENV["JEMACH_SPLIT_CMD"], width, proj_dir, sock, st_file, tui_script)
        _tui_proc_ref[] = _spawn_detached(Cmd(`sh -c $cmd_str`; dir = proj_dir))
        _tui_backend_ref[] = backend
        println("🚀 Custom jEMach TUI split launched ($backend)!")
        return nothing
    end

    if backend == :tmux
        try
            _close_tui_pane()
            cur_pane = try
                strip(read(`tmux display-message -p "#{pane_id}"`, String))
            catch
                ""
            end
            pane_arg = !isempty(cur_pane) ? cur_pane : "{left-of}"
            luajit_cmd = _tui_luajit_cmd(tui_script, pane_arg, sock, st_file)
            cmd = `tmux split-window -P -F "#{pane_id}" -h -l $width -c $proj_dir -e JEMACH_SOCKET=$sock -e JEMACH_STATE=$st_file -e JEMACH_PROJ=$proj_dir -e JEMACH_BACKEND=tmux $luajit_cmd`
            pane_id = strip(read(cmd, String))
            _tui_pane_ref[] = pane_id
            _tui_backend_ref[] = :tmux
            run(`tmux set-option -p -t $pane_id @jemach_socket $sock`)
            println("🚀 tmux TUI split opened ($pane_id)!")
        catch e
            @warn "Failed to open tmux TUI pane" exception = e
        end
    elseif backend == :zellij
        try
            direction_args = get(ENV, "JEMACH_ZELLIJ_FLOATING", "0") == "1" ? ["--floating"] : ["--direction", "right"]
            env_cmd = _tui_env_cmd(tui_script, "zellij", proj_dir, sock, st_file, :zellij)
            cmd = `zellij run $(direction_args) --name jEMach --cwd $proj_dir --close-on-exit -- $env_cmd`
            _spawn_detached(cmd)
            _tui_backend_ref[] = :zellij
            println("🚀 Zellij TUI pane opened!")
        catch e
            @warn "Failed to open Zellij TUI pane" exception = e
        end
    elseif backend == :kitty
        try
            rc_ok = false
            kitty_win_id = get(ENV, "KITTY_WINDOW_ID", "kitty")
            if !isnothing(Sys.which("kitten"))
                try
                    luajit_cmd = _tui_luajit_cmd(tui_script, kitty_win_id, sock, st_file)
                    cmd = `kitten @ launch --type=window --location=vsplit --keep-focus --title=jEMach --cwd=$proj_dir --env JEMACH_SOCKET=$sock --env JEMACH_STATE=$st_file --env JEMACH_PROJ=$proj_dir --env JEMACH_BACKEND=kitty $luajit_cmd`
                    win_id = strip(read(pipeline(cmd, stderr = devnull), String))
                    _tui_pane_ref[] = win_id
                    _tui_backend_ref[] = :kitty
                    rc_ok = true
                    println("🚀 Kitty TUI vsplit opened (window $win_id)!")
                catch
                end
            end
            if !rc_ok
                env_cmd = _tui_env_cmd(tui_script, kitty_win_id, proj_dir, sock, st_file, :kitty)
                cmd = `kitty --title=jEMach --directory=$proj_dir -o initial_window_width=$(width)c -o remember_window_size=no $env_cmd`
                _tui_proc_ref[] = _spawn_detached(cmd)
                _tui_backend_ref[] = :kitty
                println("🚀 Kitty companion TUI window opened! (Tip: set `allow_remote_control yes` in kitty.conf for in-tab vsplit)")
            end
        catch e
            @warn "Failed to open Kitty TUI window" exception = e
        end
    elseif backend == :ghostty
        try
            env_cmd = _tui_env_cmd(tui_script, "ghostty", proj_dir, sock, st_file, :ghostty)
            if haskey(ENV, "JEMACH_GHOSTTY_CMD") && !isempty(strip(ENV["JEMACH_GHOSTTY_CMD"]))
                cmd_str = _expand_split_template(ENV["JEMACH_GHOSTTY_CMD"], width, proj_dir, sock, st_file, tui_script)
                _tui_proc_ref[] = _spawn_detached(Cmd(`sh -c $cmd_str`; dir = proj_dir))
                println("🚀 Ghostty jEMach TUI custom command launched!")
            elseif Sys.isapple()
                cmd = `open -na Ghostty.app --args --title=jEMach --working-directory=$proj_dir --window-width=$width --wait-after-command=false -e $env_cmd`
                _tui_proc_ref[] = _spawn_detached(cmd)
                println("🚀 Ghostty jEMach TUI window opened!")
            else
                mode = lowercase(get(ENV, "JEMACH_GHOSTTY_MODE", "window"))
                if mode == "tab"
                    cmd = `ghostty +new-tab -e $env_cmd`
                    _tui_proc_ref[] = _spawn_detached(cmd)
                    println("🚀 Ghostty jEMach TUI tab opened!")
                else
                    cmd = `ghostty --gtk-single-instance=false --title=jEMach --working-directory=$proj_dir --window-width=$width --wait-after-command=false -e $env_cmd`
                    _tui_proc_ref[] = _spawn_detached(cmd)
                    println("🚀 Ghostty jEMach TUI window opened!")
                end
            end
            _tui_backend_ref[] = :ghostty
        catch e
            @warn "Failed to launch Ghostty TUI window." exception = e
        end
    elseif backend == :rex
        rex_bin = get(ENV, "JEMACH_REX_BIN", "rex")
        try
            if haskey(ENV, "JEMACH_REX_SPLIT_CMD") && !isempty(strip(ENV["JEMACH_REX_SPLIT_CMD"]))
                cmd_str = _expand_split_template(ENV["JEMACH_REX_SPLIT_CMD"], width, proj_dir, sock, st_file, tui_script)
                _tui_pane_ref[] = strip(read(`sh -c $cmd_str`, String))
                _tui_backend_ref[] = :rex
                println("🚀 Rex TUI split opened!")
            elseif !isnothing(Sys.which(rex_bin))
                pane_arg = get(ENV, "REX_PANE_ID", "rex")
                env_cmd = _tui_env_cmd(tui_script, pane_arg, proj_dir, sock, st_file, :rex)
                opened = false
                for candidate in (
                        `$rex_bin pane split --direction right --size $width --cwd $proj_dir -- $env_cmd`,
                        `$rex_bin split-window -h -l $width -c $proj_dir $env_cmd`,
                        `$rex_bin split --right --cwd $proj_dir -- $env_cmd`,
                    )
                    try
                        run(pipeline(candidate, stderr = devnull))
                        opened = true
                        break
                    catch
                    end
                end
                _tui_backend_ref[] = :rex
                opened ? println("🚀 Rex TUI split opened!") : @info "Rex session detected. Open a Rex split and run:\n  ./scripts/jl-assist -i\n(Or customize ENV[\"JEMACH_REX_SPLIT_CMD\"])"
            else
                @info "Rex backend selected (binary '$rex_bin' not yet in PATH). Open a split and run:\n  ./scripts/jl-assist -i"
            end
        catch e
            @warn "Failed to open Rex TUI split" exception = e
        end
    else
        @info "Terminal backend: $backend. To launch the interactive TUI in any terminal split or window, run:\n  ./scripts/jl-assist -i\n  # or directly:\n  luajit $(tui_script) standalone $(sock) $(st_file)"
    end
    return nothing
end

const _watcher_epoch = Ref{UInt64}(0)

function start(; split::Bool = true, backend::Symbol = :auto, width::Int = 65, quiet::Bool = false)
    backend != :auto && (_backend_override[] = backend)
    _load_procedures!()
    if _running[]
        if isnothing(_server_ref[]) || !isopen(_server_ref[]) || !ispath(SOCKET_PATH[])
            _start_socket_server()
        end
        !quiet && !split && @info "jEMach Watcher already running"
    else
        _ensure_session!()
        _running[] = true
        try
            _start_socket_server()
        catch
            _running[] = false
            _stop_socket_server()
            _cleanup_session!()
            rethrow()
        end
        _watcher_epoch[] += 1
        epoch = _watcher_epoch[]
        _task_ref[] = @async begin
            !quiet && @info "jEMach Watcher started — writing state to $(STATE_FILE[]) and socket $(SOCKET_PATH[]) [backend: $(detect_backend())]"
            while _running[] && _watcher_epoch[] == epoch
                if _has_active_tui_clients()
                    Base.invokelatest(publish_state)
                end
                sleep(UPDATE_INTERVAL)
            end
            !quiet && @info "jEMach Watcher stopped"
        end
    end

    if split
        Base.invokelatest(publish_state)
        _open_tui_pane(; backend = detect_backend(backend), width = width)
    end
    return nothing
end

function stop(; quiet::Bool = false)
    lock(_publish_lock) do
        _running[] = false
        _watcher_epoch[] += 1
        _last_serialized_body[] = ""
        _last_serialized_json[] = ""
        _reset_client_view_state!()
        lock(_plots_lock) do
            empty!(_plots)
            _last_plot_oid[] = UInt64(0)
        end
        _stop_socket_server()
        _close_tui_pane()
        _cleanup_session!()
    end
    !quiet && @info "jEMach Watcher stopped and TUI panel closed."
    return nothing
end

"""
    ui(; backend::Symbol = :auto, width::Int = 65)

Open the interactive jEMach TUI split/window for the current terminal or multiplexer.
"""
ui(; backend::Symbol = :auto, width::Int = 65) = start(; split = true, backend = backend, width = width, quiet = true)

"""
    backend(b::Symbol = :auto; split::Bool = true, width::Int = 65)

Switch the active jEMach terminal backend (e.g. `:ghostty`, `:kitty`, `:tmux`, `:zellij`, `:rex`)
and open/refresh the TUI panel.
"""
function backend(b::Symbol = :auto; split::Bool = true, width::Int = 65)
    b != :auto && (_backend_override[] = b)
    if _running[]
        publish_state()
        split && !_is_tui_open() && _open_tui_pane(; backend = detect_backend(b), width = width)
    else
        start(; split = split, backend = b, width = width)
    end
    return detect_backend(b)
end

function _is_tui_open()::Bool
    # Let the socket reader observe a window that was just closed before
    # interpreting a REPL command as a request to close an existing TUI.
    sleep(0.01)
    for c in _socket_clients
        isopen(c) && return true
    end
    if !isempty(_tui_pane_ref[]) && _tui_backend_ref[] == :tmux
        try
            run(pipeline(`tmux display-message -t $(_tui_pane_ref[]) -p "#{pane_id}"`, devnull))
            return true
        catch
        end
    end
    !_tui_connected_ref[] && !isnothing(_tui_proc_ref[]) && process_running(_tui_proc_ref[]) && return true
    return false
end

"""
    toggle(; backend::Symbol = :auto, width::Int = 65)

Toggle the interactive jEMach TUI split/window open or closed while keeping the REPL watcher active.
"""
function toggle(; backend::Symbol = :auto, width::Int = 65)
    if _is_tui_open()
        _disconnect_socket_clients!()
        _close_tui_pane()
        println("\e[2m◆ jEMach TUI closed (watcher remains active in background)\e[0m")
    else
        ui(; backend = backend, width = width)
    end
    return nothing
end

"""
    status()

Print whether the jEMach watcher is running, with the active backend, socket and state file.
"""
function status()
    b = detect_backend()
    return if _running[]
        println("jEMach Watcher is RUNNING [backend: $b]  →  socket: $(SOCKET_PATH[]), state: $(STATE_FILE[])")
    else
        println("jEMach Watcher is STOPPED [backend: $b]")
    end
end
