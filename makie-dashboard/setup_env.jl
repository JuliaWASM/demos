# julia --project=deliverable/env setup_env.jl — dev the local clones of the branch stack, add the rest from the registry
using Pkg
src = joinpath(@__DIR__, "..", "src")
Pkg.develop([PackageSpec(path = joinpath(src, p)) for p in
             ("WasmCodegen.jl", "WasmCompat.jl", "WasmHost.jl",
              "Makie.jl/ComputePipeline", "Makie.jl/Makie", "Makie.jl/WGLMakie")])
Pkg.add(["Bonito", "Observables", "MsgPack", "GeometryBasics", "Colors", "FreeTypeAbstraction"])
Pkg.precompile()
Pkg.status()
