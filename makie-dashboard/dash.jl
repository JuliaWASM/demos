# The dashboard: a Makie Figure built natively at build time (and serialized into the Wasm module with it).
# At run time the page forwards mouse events into `events(FIG.scene)`; Makie's own Slider and Button blocks
# react to them, their Observables drive the plots, and WGLMakie's update messages go back to the page.
module Dash
using Makie, WGLMakie, Observables, GeometryBasics
import Bonito

const W, H = 860, 560
const NX = 240
const XS = Float32[4π * (i - 1) / (NX - 1) for i in 1:NX]
const NH = 48   # heatmap cells per side
const HX = Float32[2π * (i - 1) / (NH - 1) for i in 1:NH]

# y = A sin(f x + φ), and the second series y = A/2 cos(f x)
wave(a::Float32, f::Float32, φ::Float32) = Point2f[Point2f(x, a * sin(f * x + φ)) for x in XS]
wave2(a::Float32, f::Float32) = Point2f[Point2f(x, 0.5f0 * a * cos(f * x)) for x in XS]
field(a::Float32, f::Float32) = Float32[a * sin(f * x) * cos(f * y) for x in HX, y in HX]

const FIG = Figure(size = (W, H), figure_padding = 12)
const AX = Axis(FIG[1, 1]; title = "y = A sin(f x + φ)", xlabel = "x", ylabel = "y",
                limits = (0, 4π, -3.2, 3.2), xticks = 0:2:12, yticks = -3:1:3)
const LINE = lines!(AX, wave(1.0f0, 1.0f0, 0.0f0); color = RGBAf(0.17, 0.42, 0.69, 1), linewidth = 3)
const LINE2 = lines!(AX, wave2(1.0f0, 1.0f0); color = RGBAf(0.85, 0.37, 0.2, 1), linewidth = 2)
const AX2 = Axis(FIG[1, 2]; title = "A sin(f x) cos(f y)", limits = (0, 2π, 0, 2π),
                 xticks = 0:2:6, yticks = 0:2:6, aspect = DataAspect())
const HM = heatmap!(AX2, HX, HX, field(1.0f0, 1.0f0); colorrange = (-3, 3), colormap = :viridis)

const CTRL = GridLayout(FIG[2, 1:2]; tellwidth = false)
const LA = Label(CTRL[1, 1], "A"; halign = :right)
const SA = Slider(CTRL[1, 2]; range = 0.1f0:0.1f0:3.0f0, startvalue = 1.0f0, width = 260)
const LF = Label(CTRL[1, 3], "f"; halign = :right)
const SF = Slider(CTRL[1, 4]; range = 0.2f0:0.1f0:3.0f0, startvalue = 1.0f0, width = 260)
const BT = Button(CTRL[1, 5]; label = "toggle cos")
colsize!(FIG.layout, 2, Relative(0.36))

# the state the sliders and the button drive (plain Observables, so the page can read them too)
const A = Observable(1.0f0)
const F = Observable(1.0f0)
const SHOW2 = Observable(true)
const CLICKS = Ref(0)

struct SetA end
(::SetA)(v::Float32) = (A[] = v; nothing)
struct SetF end
(::SetF)(v::Float32) = (F[] = v; nothing)
struct Toggle end
(::Toggle)(n::Int) = (CLICKS[] += 1; SHOW2[] = !SHOW2[]; nothing)
struct Redraw end
function (::Redraw)(a::Float32, f::Float32, show2::Bool)
    Makie.update!(LINE; arg1 = wave(a, f, 0.0f0))
    Makie.update!(LINE2; arg1 = wave2(a, f), visible = show2)
    Makie.update!(HM; arg3 = field(a, f))
    return
end

function connect!()
    on(SetA(), SA.value)
    on(SetF(), SF.value)
    on(Toggle(), BT.clicks)
    onany(Redraw(), A, F, SHOW2)
    return
end
end
