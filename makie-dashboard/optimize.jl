# julia --project=ENV optimize.jl IN.wasm OUT.wasm [wasm-opt options] — WasmCodegen's wasm-opt pass (Binaryen), as its own
# step: by default -O2 (the compile writes the module unoptimized)
using WasmCodegen
opts = length(ARGS) > 2 ? Cmd(ARGS[3:end]) : `-O2`
t = time()
out = WasmCodegen.wasm_opt(read(ARGS[1]), opts)
write(ARGS[2], out)
println("wasm-opt ", opts, ": ", filesize(ARGS[1]), " -> ", length(out), " bytes in ", round(time() - t; digits = 1), " s")
