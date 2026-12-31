import Foundation

/// Help copy that the unit tests can read without AppKit.
/// `HelpWindow` prepends `veraCity` to the existing Hermes page.
enum HelpContent {
    static let veraCity = """
        **Vera City**

        **Show Vera City** opens the 3D companion. Two stages share the same \
        window: the **Tea Garden**, with fireflies after dusk and butterflies, \
        dragonflies, and a breeze in daylight, and the **Synthwave Apartment**, \
        with a glowing lava lamp and pulsing floor circuits. The right-hand \
        chrome follows the stage — rounded sage and blush in the garden, sharp \
        neon cyan and purple in the apartment.

        **Character** and **Stage** are separate pickers. **Vera** and **Mia** \
        each keep their own prompt; **Character Prompt…** edits the one on \
        screen. Vera also has **Dress** color presets. Mia reads on a tablet \
        and Vera reads a book.

        Drag to orbit the camera a full 360°. Scroll or pinch to zoom. The \
        view presets frame the stage, the tea chair, the chaise, and the radio. \
        The **Time of Day** slider, **Live Clock**, and **Even Light** toggle \
        set the lighting.

        Click the character for emotes, **Move & Lock to Spot**, and \
        **Resume Calm Routine**. Click the garden cat to pet it.

        The music panel plays radio and Spotify. Spotify login is stored in a \
        private file, so a rebuilt app does not ask for the macOS password \
        again. The **Garden Ambience** mixer sets rain, breeze, and \
        birds or crickets.

        The **Voice ▾** menu under the chat transcript picks the microphone, \
        speaker, and speaking voice.

        **Focus** lies her on the chaise with Vera's book or Mia's tablet. \
        Minimizing Vera City hops the desktop pet up, and that pet is the \
        character currently selected — Vera's sprites for Vera, Mia's for Mia. \
        Switching character while the city is minimized updates the pet too.

        """

    static let requiredPhrases = [
        "Tea Garden",
        "Synthwave Apartment",
        "lava lamp",
        "floor circuits",
        "fireflies",
        "butterflies",
        "Character",
        "Stage",
        "Vera",
        "Mia",
        "Character Prompt",
        "Dress",
        "360°",
        "zoom",
        "view presets",
        "Time of Day",
        "Live Clock",
        "Even Light",
        "Move & Lock to Spot",
        "Resume Calm Routine",
        "garden cat",
        "Spotify",
        "Garden Ambience",
        "rain",
        "breeze",
        "Voice ▾",
        "Focus",
        "tablet",
        "desktop pet",
    ]
}
