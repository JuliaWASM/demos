# julia --project=ENV build.jl OUTDIR [native|compile]
#   1. builds the dashboard figure natively and exports it with Bonito (OUTDIR/raw.html: WGLMakie's initial scene),
#   2. closes the world (ComputePipeline's StaticDispatch, WasmCompat's Observables) and compiles `Prog` strictly
#      (verify = :error unless VERIFY=warn) to OUTDIR/dashboard.wasm,
#   3. runs the event script (`script.jl`) natively from the same state: OUTDIR/native.msgs (the reference bytes),
#      checking on the way that wire.jl's encoder gives Bonito's bytes for every update.
using Makie, WGLMakie, Observables, Bonito, GeometryBasics
using WasmCodegen, WasmCompat
import MsgPack, Profile

const OUT = abspath(ARGS[1])
const MODE = get(ARGS, 2, "compile")
mkpath(OUT)
include(joinpath(@__DIR__, "overrides.jl"))
include(joinpath(@__DIR__, "text_overrides.jl"))
include(joinpath(@__DIR__, "wire.jl"))
include(joinpath(@__DIR__, "dash.jl"))
Dash.connect!()
Makie.update_state_before_display!(Dash.FIG)
const SESSION = Bonito.Session(Bonito.NoConnection(); asset_server = Bonito.NoServer())
Bonito.export_static(joinpath(OUT, "raw.html"), Bonito.App(Dash.FIG); session = SESSION)
include(joinpath(@__DIR__, "prog.jl"))
Prog.attach!(SESSION)
include(joinpath(@__DIR__, "typedblocks.jl"))
include(joinpath(@__DIR__, "closeworld.jl"))
CloseWorld.static_fixes!(SESSION)
include(joinpath(@__DIR__, "script.jl"))

# the page needs the scene size and where the controls are (scene pixels, origin bottom left)
bb(b) = (r = b.layoutobservables.computedbbox[]; [left(r), bottom(r), right(r), top(r)])
json(x::AbstractString) = repr(String(x))
json(x::Real) = repr(Float64(x))
json(x::AbstractVector) = string("[", join(map(json, x), ","), "]")
json(x::AbstractDict) = string("{", join([string(json(k), ":", json(v)) for (k, v) in x], ","), "}")
write(joinpath(OUT, "layout.json"), json(Dict("width" => Dash.W, "height" => Dash.H, "sliderA" => bb(Dash.SA),
    "sliderF" => bb(Dash.SF), "button" => bb(Dash.BT), "session" => Prog.SESSION[].id,
    "ids" => collect(Prog.IDS), "script" => Script.STEPS)))

if MODE == "compile"
    t0 = time()
    CloseWorld.prepare!()
    println("closed the world in ", round(time() - t0; digits = 1), " s"); flush(stdout)
    verify = Symbol(get(ENV, "VERIFY", "error"))
    cfg = WasmCodegen.Config(; host = :wasi, trim = :safe, verify, on_unsupported = :error, shell_first_mutables = true,
                             progress = get(ENV, "PROGRESS", "0") == "1",
                             optimize = nothing)   # (wasm-opt runs as its own step: optimize.jl)
    only = split(get(ENV, "ENTRIES", ""), ",", keepempty = false)   # (a subset, to bisect a compile)
    entries = [WasmCodegen.Entry(getfield(Prog, k), v; name = String(k)) for (k, v) in pairs(Prog.ENTRIES)
               if isempty(only) || String(k) in only]
    # (the build's Bonito session and WGLMakie screen hold Tasks, which a module can't contain: out of reach while compiling)
    session = Prog.BONITO_SESSION[]; Prog.BONITO_SESSION[] = nothing
    scenes = Scene[]; allscenes(sc) = (push!(scenes, sc); foreach(allscenes, sc.children)); allscenes(Dash.FIG.scene)
    screens = [copy(sc.current_screens) for sc in scenes]; foreach(sc -> empty!(sc.current_screens), scenes)
    t = time()
    c = try
        WasmCodegen.compile(entries; config = cfg)
    catch err
        println("COMPILE FAILED after ", round(time() - t; digits = 1), " s: ", typeof(err))
        open(io -> showerror(io, err, catch_backtrace()), joinpath(OUT, "errors.txt"), "w")
        s = sprint(showerror, err)
        println(count("\nError", "\n" * s), " verifier errors; peak RSS ", round(Sys.maxrss() / 2^20), " MiB")
        exit(2)
    end
    Prog.BONITO_SESSION[] = session; foreach(append!, [sc.current_screens for sc in scenes], screens)
    println("compiled in ", round(time() - t; digits = 1), " s: ", length(c.bytes), " bytes, peak RSS ",
            round(Sys.maxrss() / 2^20), " MiB")
    # (what the serialized heap holds: objects by type)
    let img = c.cgm.image, counts = Dict{Any, Int}()
        for k in keys(img.globals); T = typeof(k); counts[T] = get(counts, T, 0) + 1; end
        open(joinpath(OUT, "image_types.txt"), "w") do io
            println(io, length(img.globals), " objects, ", length(img.arrays), " arrays")
            for (T, n) in first(sort!(collect(counts); by = last, rev = true), 60)
                println(io, n, "  ", first(string(T), 200))
            end
        end
    end
    rep = isassigned(c.world.trim_report) ? c.world.trim_report[] : ""
    isempty(rep) || write(joinpath(OUT, "verifier.txt"), rep)
    write(joinpath(OUT, "dashboard.wasm"), c.bytes)
end

# the native reference, from the state the module was compiled with
MODE == "listeners" || Script.run_native(joinpath(OUT, "native.msgs"))
