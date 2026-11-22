# capped.sh LOG SECONDS setup_env.jl [instantiate|resolve] — the Julia project env/ (run by bootstrap.sh)
#   instantiate (default): install exactly the committed env/Manifest.toml (the clones in src/ are dev'd by path)
#   resolve: regenerate env/ from scratch: dev the clones of src/, add the rest from the registry (then commit
#            env/Project.toml and env/Manifest.toml)
using Pkg
const MODE = get(ARGS, 1, "instantiate")
if MODE == "resolve"
    for f in ("Project.toml", "Manifest.toml")
        rm(joinpath(dirname(Base.active_project()), f); force = true)
    end
    mkpath(dirname(Base.active_project()))
    # (relative paths: the Manifest records them relative to env/, so it works from any checkout)
    cd(dirname(Base.active_project())) do
        Pkg.develop([PackageSpec(path = joinpath("..", "src", p)) for p in
                     ("WasmCodegen.jl", "WasmCompat.jl", "WasmHost.jl",
                      "Makie.jl/ComputePipeline", "Makie.jl/Makie", "Makie.jl/WGLMakie")])
    end
    Pkg.add([PackageSpec(name = "Bonito", version = v"5.3.1"); [PackageSpec(name = n) for n in
             ("Observables", "MsgPack", "GeometryBasics", "Colors", "FreeTypeAbstraction")]])
elseif MODE == "instantiate"
    isfile(joinpath(dirname(Base.active_project()), "Manifest.toml")) || error("no env/Manifest.toml")
    Pkg.instantiate()
else
    error("setup_env.jl: unknown mode $MODE")
end
Pkg.precompile()
Pkg.status()
