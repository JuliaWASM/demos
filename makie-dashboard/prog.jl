# The program compiled to Wasm: entry points the page calls with its mouse events, and the queue of WGLMakie
# update messages (Bonito's wire bytes) the page passes to WGLMakie's JS client.
# Included after the figure is exported (`build.jl`): its constants are the exported figure's plots and ids.
module Prog
using Makie, WGLMakie, Observables
import Bonito
using ..Dash: Dash, FIG, SA, SF, BT, A, F, SHOW2, CLICKS
using ..Wire

const SCENE = FIG.scene
const EV = events(SCENE)

# the atomic plots that change at run time (ours, and the Slider and Button blocks' own): a Tuple, so each is
# polled with its concrete type
live_plots() = unique(vcat(Makie.collect_atomic_plots(Dash.LINE), Makie.collect_atomic_plots(Dash.LINE2),
                           Makie.collect_atomic_plots(Dash.HM), Makie.collect_atomic_plots(SA.blockscene),
                           Makie.collect_atomic_plots(SF.blockscene), Makie.collect_atomic_plots(BT.blockscene)))
const PLOTS = Tuple(live_plots())
const UPDATERS = Tuple(p.attributes[:wgl_update_obs][]::Observable{Any} for p in PLOTS)
const IDS = map(o -> o.id, UPDATERS)
const BONITO_SESSION = Ref{Any}(nothing)   # (native reference only; emptied while compiling: it holds Tasks)
const SESSION = Ref(Wire.Session("", ""))

const LOG = Pair{Int, Any}[]
struct Recorder
    i::Int
end
(r::Recorder)(@nospecialize(u)) = (push!(LOG, r.i => u); nothing)
const MSGS = Vector{UInt8}[]

# one message: natively Bonito's serialization; in Wasm (overlay) the update arrives encoded (wire.jl)
# (natively, every message is also checked against wire.jl's encoder)
const CHECKED = Ref(0)
function encode(i::Int, @nospecialize(data))
    b = Wire.message(BONITO_SESSION[]::Bonito.Session, IDS[i], data)
    Wire.message_via_wire(BONITO_SESSION[]::Bonito.Session, IDS[i], data::Vector{Any}) == b ||
        error("wire.jl's bytes differ from Bonito's for plot $i")
    CHECKED[] += 1
    return b
end
Base.Experimental.@overlay Wire.WASM encode(i::Int, @nospecialize(data)) =
    Wire.message(SESSION[], IDS[i], (data::Vector{Any})[1]::Wire.Encoded)

@generated function poll!(plots::Tuple)
    return Expr(:block, [:(getfield(plots, $k).attributes[:wgl_renderobject][]) for k in 1:fieldcount(plots)]..., nothing)
end

"Pull WGLMakie's render objects (its poll loop), queue each update's message; the number queued."
function flush!()::Int32
    poll!(PLOTS)
    for (i, u) in LOG
        data = u isa Bonito.LargeUpdate ? u.data : u
        push!(MSGS, encode(i, data))
    end
    empty!(LOG)
    return Int32(length(MSGS))
end

# ---- entry points (exports of the module) ----
# An exception in an entry point is printed (to stderr: the page's console) and the entry returns -1, rather than
# trapping out of the module. What it is, without a dynamic `showerror` (trim-safe):
function describe(@nospecialize(e))::String
    SD = Makie.ComputePipeline.StaticDispatch
    e isa SD.StaticDispatchError && return string("StaticDispatchError(:", e.kind, ", :", e.name, ")")
    e isa ErrorException && return string("ErrorException: ", str(e.msg))
    e isa ArgumentError && return string("ArgumentError: ", str(e.msg))
    e isa KeyError && return "KeyError"
    e isa BoundsError && return "BoundsError"
    e isa MethodError && return "MethodError"
    e isa TypeError && return string("TypeError in ", e.func)
    e isa UndefRefError && return "UndefRefError"
    e isa AssertionError && return string("AssertionError: ", str(e.msg))
    e isa DimensionMismatch && return string("DimensionMismatch: ", str(e.msg))
    e isa Makie.ComputePipeline.ResolveException && return string("ResolveException: ", describe(e.error))
    return "another exception type"
end
str(@nospecialize(s)) = s isa String ? s : "(message not a String)"
const ERRORS = Ref(0)
function guarded(f::F)::Int32 where {F}
    try
        return f()
    catch e
        ERRORS[] += 1
        write(Core.stderr, string("dashboard: ", describe(e), "\n"))
        return Int32(-1)
    end
end
"The mouse moved to `(x, y)`: scene pixels, origin at the bottom left (Makie's convention)."
mouse_move(x::Float64, y::Float64)::Int32 = guarded(() -> (EV.mouseposition[] = (x, y); flush!()))
"The left button went down (`press = 1`) or up (`0`)."
mouse_button(press::Int32)::Int32 = guarded() do
    EV.mousebutton[] = Makie.MouseButtonEvent(Makie.Mouse.left, press == Int32(1) ? Makie.Mouse.press : Makie.Mouse.release)
    return flush!()
end
"The mouse left the canvas."
mouse_out()::Int32 = guarded(() -> (EV.entered_window[] = false; flush!()))
"Set slider `i` (1: A, 2: f) to the closest value of its range: the same Observables as a drag."
set_slider(i::Int32, v::Float64)::Int32 = guarded() do
    Makie.set_close_to!(i == Int32(1) ? SA : SF, Float32(v))
    return flush!()
end
"Click the button without the mouse."
click_button()::Int32 = guarded(() -> (BT.clicks[] = (BT.clicks[]::Int) + 1; flush!()))
"The dashboard's state: 1 A, 2 f, 3 second series shown (0/1), 4 clicks"
function state(i::Int32)::Float64
    i == Int32(1) && return Float64(A[])
    i == Int32(2) && return Float64(F[])
    i == Int32(3) && return SHOW2[] ? 1.0 : 0.0
    i == Int32(4) && return Float64(CLICKS[])
    return NaN
end
msg_count()::Int32 = Int32(length(MSGS))
msg_len(i::Int32)::Int32 = Int32(length(MSGS[i]))
"Bytes 4j-3 .. 4j of message i, little endian (zero past its end)."
function msg_word(i::Int32, j::Int32)::Int32
    m = MSGS[i]
    w = UInt32(0)
    for b in 0:3
        k = 4 * (Int(j) - 1) + b + 1
        k <= length(m) && (w |= UInt32(m[k]) << (8b))
    end
    return reinterpret(Int32, w)
end
clear_msgs()::Int32 = (empty!(MSGS); Int32(0))

const ENTRIES = (mouse_move = (Float64, Float64), mouse_button = (Int32,), mouse_out = (), set_slider = (Int32, Float64),
                 click_button = (), state = (Int32,), msg_count = (), msg_len = (Int32,), msg_word = (Int32, Int32),
                 clear_msgs = ())

"Natively, after the export: the session's ids, our recorders in place of Bonito's updaters."
function attach!(session::Bonito.Session)
    BONITO_SESSION[] = session
    sc = Bonito.SessionCache(session, Bonito.OrderedDict{String, Any}())
    SESSION[] = Wire.Session(sc.session_id, sc.session_type)
    for (i, o) in enumerate(UPDATERS)
        for (_, f) in copy(Observables.listeners(o))
            f isa Bonito.JSUpdateObservable && off(o, f)
        end
        on(Recorder(i), o)
    end
    return
end
end
