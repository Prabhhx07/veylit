// The one file to edit when a new version comes out: every page reads the version,
// the size, the news line and the feature card from here.
//
// Then run `python3 scripts/site-seo.py`. It copies the version and size into the parts
// search engines read, rebuilds the sitemap, and stops if the app says a different version.
window.VEYLIT = {
  version: "2.5",
  size: "6 MB",
  notes: "https://github.com/code-savan/veylit/releases/latest",

  // The line that scrolls across the top. *Stars* make italics.
  // `show` opens that feature in the card.
  news: [
    { emoji: "📱", text: "New: your notch sends files to *Android*. Scan the code, and they're on the phone", show: "send" },
    { emoji: "🤫", text: "Did you know? Share your screen in Zoom and your notes *hide themselves*", show: "privacy" },
    { emoji: "↩️", text: "Quit the wrong app? Press ⌃⌥Z. *That never happened*", show: "undo" },
    { emoji: "🪟", text: "Windows needs *nothing* installed. The PC asks, you click Save", show: "send" },
    { emoji: "🔐", text: "New: keep your copies behind *Touch ID*", show: "copies" },
    { emoji: "📋", text: "That thing you copied this morning? ⌃⌥V. *Still there*", show: "copies" },
    { emoji: "🖐️", text: "Did you know? Swipe two fingers on the notch and the song *skips*", show: "music" },
    { emoji: "🪄", text: "New: drop a window on the notch and it lands on *another desktop*", show: "desktops" },
    { emoji: "🗄️", text: "Hold a file in the notch while you go and find *where it belongs*", show: "shelf" },
    { emoji: "📅", text: "Google Calendar? Add it once, and Join is *one click away*", show: "meeting" },
    { emoji: "💸", text: "Free. All of it. *No, really*" }
  ],

  // The card behind the version number. Clips are drawn by the app itself (see README, "The website").
  features: [
    { id: "send", name: "Send", title: "Send to Windows and Android", fresh: true,
      text: "Drag files onto the notch, let go on Drop, then pick the PC or scan the code with the phone. It uses what Windows and Android already have, so there's nothing to install there." },
    { id: "music", name: "Music", title: "Whatever is playing", keys: "⌃⌥Space",
      text: "Artwork, a live waveform, skip, scrub and volume. Spotify and your browser can sit side by side." },
    { id: "copies", name: "Copies", title: "Everything you copied", keys: "⌃⌥V",
      text: "Text, links, pictures and files in one window. Search, then press Return to paste. Lock it with Touch ID if you like. What your password manager copies is never kept." },
    { id: "note", name: "Notes", title: "A note over anything", keys: "⌃⌥N",
      text: "It floats above whatever you're doing, full screen too, and can save to Apple Notes." },
    { id: "undo", name: "Undo", title: "Bring it back", keys: "⌃⌥Z",
      text: "Reopens the app you just quit, or puts back a file you moved, renamed or threw away." },
    { id: "shelf", name: "Shelf", title: "Hold on to a file",
      text: "Drop it on the notch, change windows, then drag it out where it belongs. The original never moves." },
    { id: "meeting", name: "Meetings", title: "Join on time",
      text: "The notch counts down to your next call, and Join is one click. Works with every calendar on your Mac, Google included." },
    { id: "focus", name: "Focus", title: "A timer you can't lose",
      text: "Pick a time and get to work. It ticks down in the notch and the menu bar." },
    { id: "devices", name: "Batteries", title: "Every battery at once",
      text: "AirPods, mouse, keyboard and the Mac itself, in one click." },
    { id: "desktops", name: "Desktops", title: "Move windows between desktops", fresh: true,
      text: "Drag a window to the notch and let go on another desktop. It's off until you turn it on." },
    { id: "privacy", name: "Privacy", title: "Hidden when you share", keys: "⌃⌥P",
      text: "Song titles, meetings and notes disappear while you share your screen in Zoom, Teams or Webex. Sharing from a browser? Press the keys yourself." },
    { id: "light", name: "Light", title: "The screen answers",
      text: "A soft light runs round the edge when you plug in, connect headphones or run low. Switch off the ones you don't want." },
    { id: "login", name: "Start up", title: "There when your Mac wakes",
      text: "Turn it on once and Veylit is up before you've opened a thing." }
  ]
};
