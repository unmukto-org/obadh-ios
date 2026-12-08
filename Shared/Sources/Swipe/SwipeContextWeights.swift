/// How the swipe decoder weighs the engine's next-word model: one weight per
/// `SwipeContextRescorer.Feature`, in that order, fitted by
/// Tools/Swipe/fit_context.py on swiped sentences of BanglaTLit's validation
/// split, and the look-back settings chosen on the development sentences.
/// See docs/swipe-typing.md.
/// Do not edit by hand.
public enum SwipeContextWeights {
    public static let fitted: [Float] = [
        0.87514, -13.40827, 0.85027, 0.38293, -1.25809, -0.92738, -0.94053, -2.23848, -2.45206
    ]
    /// How many of the decoder's candidates are asked about.
    public static let poolSize = 32
    /// How much better a pair of swipes must read with another first word
    /// before the first word is changed.
    public static let lookBackMargin: Float = 5.0
    /// How many readings of the previous swipe are weighed, the written one
    /// included.
    public static let lookBackAlternatives = 3
}
