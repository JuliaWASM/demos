# The event script: the same steps natively (here) and in Wasm (`run_wasm.mjs`), whose messages are compared
# byte for byte. Steps are scene pixels (origin bottom left), as the page sends them.
module Script
using Makie
using ..Dash, ..Prog, ..Wire

# the x of a slider's knob at `frac` of its track, and the track's y
function knob(s, frac)
    r = s.layoutobservables.computedbbox[]
    h = height(r)
    return [left(r) + h / 2 + frac * (width(r) - h), bottom(r) + h / 2]
end
function center(b)
    r = b.layoutobservables.computedbbox[]
    return [left(r) + width(r) / 2, bottom(r) + height(r) / 2]
end
drag(s, f0, f1; n = 6) = vcat([Any["move", knob(s, f0)...], Any["down"]],
                              [Any["move", knob(s, f0 + (f1 - f0) * k / n)...] for k in 1:n], [Any["up"]])
const STEPS = vcat(
    drag(Dash.SA, 9 / 29, 0.8),                         # A: 1.0 -> 2.4 by dragging its knob
    drag(Dash.SF, 8 / 28, 0.75),                        # f: 1.0 -> 2.3
    [Any["move", center(Dash.BT)...], Any["down"], Any["up"]],   # the button: hide the second series
    [Any["move", 20.0, 20.0]],                         # away from the button
    [Any["slider", 1, 0.5], Any["click"]],             # without the mouse: A = 0.5, show the series again
)

function step!(s::Vector{Any})::Int32
    op = s[1]
    op == "move" && return Prog.mouse_move(Float64(s[2]), Float64(s[3]))
    op == "down" && return Prog.mouse_button(Int32(1))
    op == "up" && return Prog.mouse_button(Int32(0))
    op == "slider" && return Prog.set_slider(Int32(s[2]), Float64(s[3]))
    op == "click" && return Prog.click_button()
    error("unknown step $op")
end

# framing: per step, u32 count, then per message u32 length and the bytes
u32!(io, n) = write(io, htol(UInt32(n)))
function run_native(path)
    open(path, "w") do io
        for s in STEPS
            n = step!(s)
            u32!(io, n)
            for k in 1:n
                m = Prog.MSGS[k]
                u32!(io, length(m)); write(io, m)
            end
            Prog.clear_msgs()
        end
    end
    println("native: ", length(STEPS), " steps; A = ", Dash.A[], ", f = ", Dash.F[], ", shown = ", Dash.SHOW2[],
            ", clicks = ", Dash.CLICKS[], "; ", Prog.CHECKED[], " updates checked against wire.jl; ", filesize(path), " bytes of messages")
    return
end
end
