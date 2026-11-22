# The build-time closed world of the dashboard (natively, after the export, before compiling):
# - the figure's event listeners are pruned to what the page drives: the Slider and Button blocks' mouse state
#   machines and Makie's button-state bookkeeping. (The Axis interactions, the scroll and keyboard forwarding of the
#   axes, and window-close cleanups are removed: the page never sends those events, and their code would be compiled.)
# - ComputePipeline's StaticDispatch compiles the edges from the inputs that change at run time to the WGLMakie
#   render objects of the live plots;
# - WasmCompat records the types of the observables and listeners reachable from the program.
module CloseWorld
using Makie, WGLMakie, Observables
import Bonito, WasmCompat
using ..Dash, ..Prog, ..TextOverrides, ..TypedBlocks
const CP = Makie.ComputePipeline

block_scenes() = (Dash.SA.blockscene, Dash.SF.blockscene, Dash.BT.blockscene)
# a listener of a mouse event of one of the blocks we keep: its first field is the block's scene
function kept(l)
    nameof(typeof(l)) in (Symbol("#connect_states!##0#connect_states!##1"),) && return true
    fieldcount(typeof(l)) > 0 || return false
    s = getfield(l, 1)
    return s isa Scene && any(b -> s === b, block_scenes())
end
function prune_events!()
    ev = events(Dash.FIG.scene)
    removed = 0
    for f in fieldnames(typeof(ev))
        o = getfield(ev, f)
        o isa Observables.AbstractObservable || continue
        for (_, l) in copy(Observables.listeners(o))
            f in (:mouseposition, :mousebutton, :entered_window) && kept(l) && continue
            off(o, l); removed += 1
        end
    end
    println("pruned ", removed, " event listeners; kept: ",
            join([string(f, " ", length(Observables.listeners(getfield(ev, f)))) for f in (:mouseposition, :mousebutton)], ", "))
    return
end

# The layout is fixed once the figure is built (no resize, no block changes size at run time): the listeners of the
# blocks' and grid layouts' layout observables are removed. (They are reachable from the Button's label and the
# Slider's line width, and GridLayoutBase.update! hits a WasmCodegen bug: WALLS.md.)
function prune_layout!()
    los = Any[]
    walk(gl::Makie.GridLayout) = (push!(los, gl.layoutobservables); foreach(c -> walk(c.content), gl.content))
    walk(b::Makie.Block) = push!(los, b.layoutobservables)
    walk(@nospecialize(x)) = nothing
    walk(Dash.FIG.layout)
    removed = 0
    for lo in los, f in fieldnames(typeof(lo))
        o = getfield(lo, f)
        o isa Observables.AbstractObservable || continue
        for (_, l) in copy(Observables.listeners(o))
            off(o, l); removed += 1
        end
    end
    println("pruned ", removed, " layout listeners of ", length(los), " layoutables")
    return
end

function all_plots()
    out = Any[]
    walk(p) = (push!(out, p); foreach(walk, p.plots))
    walks(s) = (foreach(walk, s.plots); foreach(walks, s.children))
    walks(Dash.FIG.scene)
    return out
end

# Bonito's own updaters (`JSUpdateObservable`) of the exported observables: in Wasm the program queues its messages
# itself (Prog's recorders on the plots' update observables). The other exported observables (cameras, scene
# settings) don't change at run time. And WGLMakie's glyph watcher on the update observables of text plots: it sends
# new glyphs to the atlas, and the labels only change color.
function remove_session_listeners!(session)
    n = 0
    for (_, entry) in session.session_objects
        o = entry.object
        o isa Observables.AbstractObservable || continue
        for (_, l) in copy(Observables.listeners(o))
            l isa Bonito.JSUpdateObservable && (off(o, l); n += 1)
        end
    end
    for p in all_plots()
        haskey(p.attributes, :wgl_update_obs) || continue
        o = p.attributes[:wgl_update_obs][]
        o isa Observables.AbstractObservable || continue
        for (_, l) in copy(Observables.listeners(o))
            l isa Prog.Recorder || (off(o, l); n += 1)
        end
    end
    println("removed ", n, " session listeners")
    return
end

# The theme's observables (the scene's theme is Makie's current default theme) keep an `add_theme!` listener of every
# plot made in the build process, orphaned ones included: through them the module's image held ~830 dead compute
# graphs (1.29 M Wasm globals, over V8's limit of 1 M). The theme doesn't change at run time.
function prune_theme!()
    n = 0
    seen = Base.IdSet{Any}()
    function walk(a)
        a in seen && return; push!(seen, a)
        for (_, v) in a.attributes
            if v isa Makie.Attributes
                walk(v)
            elseif v isa Observables.AbstractObservable
                for (_, l) in copy(Observables.listeners(v)); off(v, l); n += 1; end
            end
        end
    end
    walk(Dash.FIG.scene.theme); walk(Makie.CURRENT_DEFAULT_THEME)
    println("pruned ", n, " theme listeners")
    return
end

"Natively, in both modes (the native reference runs the same figure): the figure as the module will have it."
function static_fixes!(session)
    prune_events!()
    prune_layout!()
    prune_theme!()
    remove_session_listeners!(session)
    TypedBlocks.install!(Dash.SA)
    TypedBlocks.install!(Dash.BT)
    prune_dead!()
    return
end

# Observables that can fire at run time: from the page's events, the program's state and the live plots' graphs,
# forward through each listener (the observables it captures, a map's result, a graph it feeds). Every other
# observable of the figure keeps its listeners natively but loses them here: they never run, and WasmCompat compiles
# the listeners of each observable *type* together, so the axes' and the layout's would be compiled with the
# sliders' (`Observable{Point2f}`, `Observable{Any}`, ...).
function live_graphs()
    gs = Any[]
    add(p) = (p.attributes in gs || push!(gs, p.attributes); foreach(add, p.plots))
    top(p) = p.parent isa Makie.Plot ? top(p.parent) : p
    foreach(p -> add(top(p)), Prog.PLOTS)
    append!(gs, (Dash.SA.attributes, Dash.SF.attributes, Dash.BT.attributes))
    return gs
end
# the observables a listener can set, directly or through the objects it captures (not through scenes, blocks,
# plots and graphs: a graph it feeds is followed as a graph)
const OPAQUE = Union{Scene, Makie.Block, Makie.Figure, Makie.GridLayout, Makie.Plot, CP.ComputeGraph, Module, Type,
                     String, Symbol}
function reachable_obs!(out, @nospecialize(x), depth, seen)
    (isbitstype(typeof(x)) || x isa OPAQUE) && return
    ismutable(x) && (x in seen ? (return) : push!(seen, x))
    if x isa Observables.AbstractObservable
        push!(out, x); return
    end
    depth >= 3 && return
    if x isa AbstractDict
        foreach(v -> reachable_obs!(out, v, depth + 1, seen), values(x))
    elseif x isa Union{AbstractArray, Core.SimpleVector}
        isbitstype(eltype(x)) && return
        for i in eachindex(x)
            isassigned(x, i) && reachable_obs!(out, x[i], depth + 1, seen)
        end
    else
        for i in 1:nfields(x)
            isdefined(x, i) && reachable_obs!(out, getfield(x, i), depth + 1, seen)
        end
    end
    return
end
# a graph that changes: its observables, and those of its plot's children (recipe graphs feed theirs)
# (of the blocks' graphs, only these nodes change at run time)
block_keys() = IdDict{Any, Any}(Dash.SA.attributes => (:value,), Dash.SF.attributes => (:value,), Dash.BT.attributes => (:clicks,))
function graph_obs!(out, g, plot_of)
    push!(out, g.onchange)
    ks = get(block_keys(), g, nothing)
    ks === nothing ? append!(out, values(g.observables)) :
        foreach(k -> haskey(g.observables, k) && push!(out, g.observables[k]), ks)
    p = get(plot_of, g, nothing)
    p === nothing || foreach(c -> graph_obs!(out, c.attributes, plot_of), p.plots)
    return
end

const LIVE = Base.IdSet{Any}()
# a listener that sets a graph's input: (graph, key), or nothing (ComputePipeline's updater, or Makie's
# `add_or_connect_value!` closure, whose fields are the graph and the key)
function graph_input(@nospecialize(l))
    l isa CP.ObservableInputUpdater && return (l.graph, l.key)
    T = typeof(l)
    if fieldcount(T) == 2 && fieldtype(T, 1) === CP.ComputeGraph && fieldtype(T, 2) === Symbol
        g, k = getfield(l, 1), getfield(l, 2)
        haskey(g.inputs, k) && return (g, k)
    end
    return nothing
end
function prune_dead!()
    ext = Base.get_extension(WasmCompat, :WasmCompatObservablesExt)
    plot_of = IdDict{Any, Any}(p.attributes => p for p in all_plots())
    ev = events(Dash.FIG.scene)
    sources = Any[ev.mouseposition, ev.mousebutton, ev.entered_window, Dash.A, Dash.F, Dash.SHOW2, Prog.UPDATERS...]
    foreach(g -> graph_obs!(sources, g, plot_of), live_graphs())
    live = Base.IdSet{Any}(); queue = copy(sources)
    while !isempty(queue)
        o = pop!(queue)
        o in live && continue
        push!(live, o)
        for (_, l) in Observables.listeners(o)
            if l isa CP.GraphObservablesUpdater
                graph_obs!(queue, l.graph, plot_of)
            elseif graph_input(l) !== nothing
                graph_obs!(queue, graph_input(l)[1], plot_of)
            elseif l isa Observables.MapCallback
                push!(queue, l.result)
            else
                reachable_obs!(queue, l, 0, Base.IdSet{Any}())
            end
        end
    end
    # every observable the closed world would find
    allobs = Any[]; seen = Base.IdSet{Any}()
    foreach(r -> ext.scan_root!(allobs, seen, r), roots())
    i = 1
    while i <= length(allobs)
        o = allobs[i]; i += 1
        for (_, l) in Observables.listeners(o)
            ext.scan!(allobs, seen, l, 0)
        end
        o isa Observable && foreach(of -> ext.scan!(allobs, seen, of.observable, 0), o.inputs)
    end
    n = 0; m = 0
    for o in allobs
        o in live && continue
        m += 1
        for (_, l) in copy(Observables.listeners(o))
            off(o, l); n += 1
        end
    end
    union!(LIVE, live)
    println("liveness: ", length(live), " live observables; ", n, " listeners removed from ", m, " dead ones")
    return
end

# the closed world's roots (see prepare!)
roots() = (Prog, Dash, Dash.FIG.scene, Prog.UPDATERS..., events(Dash.FIG.scene).mouseposition,
           events(Dash.FIG.scene).mousebutton, events(Dash.FIG.scene).entered_window)

# The search from the roots stops 3 fields deep, short of e.g. the Sliders' `value` observables (`Observable{Any}`,
# listened to by `SetA`/`SetF`): the listeners of live observables it missed are declared. (The live observables
# as roots instead: their search reaches much more, and the compile grew past 12 GiB: WALLS.md)
function declare_live_listeners!(OW)
    ext = Base.get_extension(WasmCompat, :WasmCompatObservablesExt)
    rec = ext.scan_roots(roots())
    for o in LIVE, (_, l) in Observables.listeners(o)
        typeof(l) in get(rec.listeners, typeof(o), Any[]) && continue
        # (not the texts' PlotSpec observables: never notified in Wasm, text_overrides.jl's sync_observable_value!)
        occursin("PlotSpec", string(typeof(o))) && continue
        println("declared: ", typeof(o), " <- ", first(string(typeof(l)), 120))
        OW.register_listener!(o, typeof(l))
        isconcretetype(ext.obs_eltype(typeof(o))) || OW.register_value!(o, typeof(o[]))
    end
    return
end
"Natively: every listener type the closed world would record (to choose the exclusions)."
function listener_types()
    ext = Base.get_extension(WasmCompat, :WasmCompatObservablesExt)
    rec = ext.scan_roots(roots())
    return unique!(Any[F for Fs in values(rec.listeners) for F in Fs])
end

# Listeners the closed world leaves out (a call would throw): the axes' limits, dim conversions and tick updates,
# transformations, cameras, WGLMakie's scene serialization and the layout's `connect!`s. None of their observables
# change at run time (fixed limits, fixed layout, no camera movement).
const EXCLUDED = ("DimConversions", "connect_conversions", "initialize_limit_computations", "needs_tick_update",
                  "render_with_init", "serialize_scene", "handle_transformation!", "{Transformation}", "GridLayoutBase",
                  "Observable{HyperRectangle{2, Int64}}}", "Observable{Vec{3, Float32}}}", "CameraLift")
excluded() = Any[T for T in listener_types() if any(p -> occursin(p, string(T)), EXCLUDED)]

function prepare!()
    # text: no FreeType at run time (the Button's label only changes color)
    TextOverrides.prepare!(Char(32):Char(126))
    texts = [p for p in all_plots() if p isa Makie.Text]
    TextOverrides.no_text_specs!(texts...)
    TextOverrides.typed_text_args!(texts...)

    WGLMakie.poll_all_plots(Dash.FIG.scene)
    empty!(Prog.LOG)
    # (the graphs that change at run time: the live plots', with their recipe parents, and the blocks'. The axes'
    # plots, titles and tick labels don't change: their graphs stay as they are, never resolved at run time)
    plots = Any[]
    tree(p) = (p in plots || push!(plots, p); foreach(tree, p.plots))
    top(p) = p.parent isa Makie.Plot ? top(p.parent) : p
    foreach(p -> tree(top(p)), Prog.PLOTS)   # (whole recipe trees: a text's PlotList child too)
    graphs = Any[p.attributes for p in plots]
    # (the blocks' own attribute graphs: a Slider's `value` lives there)
    for b in (Dash.SA, Dash.SF, Dash.BT)
        push!(graphs, b.attributes)
    end
    inputs = Any[Dash.LINE.attributes.inputs[:arg1], Dash.LINE2.attributes.inputs[:arg1],
                 Dash.LINE2.attributes.inputs[:visible], Dash.HM.attributes.inputs[:arg3]]
    # (of the blocks' attributes, only these change at run time)
    append!(inputs, (Dash.SA.attributes.inputs[:value], Dash.SF.attributes.inputs[:value], Dash.BT.attributes.inputs[:clicks]))
    append!(inputs, CP.StaticDispatch.observable_inputs(Dash.FIG.scene.compute, graphs...))
    # (and the inputs fed by live observables: the knob's markersize wasn't found above)
    for o in LIVE, (_, l) in Observables.listeners(o)
        gk = graph_input(l)
        gk === nothing || push!(inputs, gk[1].inputs[gk[2]])
    end
    outputs = Any[p.attributes[:wgl_renderobject] for p in Prog.PLOTS]
    for g in graphs, k in keys(g.observables)
        node = g.outputs[k]
        CP.hasparent(node) && (push!(inputs, node); push!(outputs, node))
    end
    CP.StaticDispatch.install!(Dash.FIG.scene.compute, graphs...; inputs, outputs)

    OW = WasmCompat.Observables
    foreach(o -> OW.register_value!(o, Bonito.LargeUpdate), Prog.UPDATERS)
    ev = events(Dash.FIG.scene)
    # (roots: the program's modules and the scene. Narrower roots, the events and the blocks' attribute observables,
    # made the inference of `click_button` grow past 12 GiB: WALLS.md)
    declare_live_listeners!(OW)
    OW.close_world!(roots()...; exclude = Tuple(excluded()))
    return
end
end
