// Every release, newest first. The home page shows the latest few; /changelog shows them all.
export const releases = [
  {
    version: "0.1.5", date: "2026-12-25", title: "Try Yappy Dive",
    changes: [
      "Say “Yappy Dive” to work in your apps by voice. Try “open Calculator”, then “put this window on the left”. Press Esc or say “stop” to finish.",
      "Dive is experimental and off by default. In Settings › Privacy, download the 3.35 GB model and enable Dive. It needs window sharing and runs on your Mac.",
      "“Yappy, where’s …” can point to a control in the current app.",
      "Yappy checks the text before sending a dictated message or changing your last dictation. If it can’t verify a correction, click the suggestion to copy it.",
    ],
  },
  {
    version: "0.1.4", date: "2026-12-19", title: "Mac actions and search in the notch",
    changes: [
      "“Yappy, open Safari” opens apps and sites, controls music, moves windows and sets timers.",
      "“Yappy, search …” can answer in the notch, if you turn it on in Settings.",
      "App names are recognised across accents after “Yappy”.",
      "The microphone picker in the menu bar stays steady.",
    ],
  },
  {
    version: "0.1.3", date: "2026-12-19", title: "The notch grows with what it shows",
    changes: ["Live words get up to four lines, and answers up to twelve."],
  },
  {
    version: "0.1.2", date: "2026-12-17", title: "Yappy in the notch",
    changes: [
      "On a MacBook, Yappy lives in the camera notch. Other screens keep the pill.",
      "Words you take back drop out: “Tuesday, sorry, Thursday”.",
      "Change your last dictation by voice: “make it Thursday”, “make it shorter”.",
      "Ask “Yappy, …” and the answer shows in the notch.",
      "A daily check tells you when an update is out.",
    ],
  },
  {
    version: "0.1.1", date: "2026-12-09", title: "13 more languages",
    changes: [
      "Add any of 13 European languages next to English in Settings.",
      "The window title and selection are read only for “Yappy, …” requests.",
    ],
  },
  {
    version: "0.1.0", date: "2026-12-06", title: "First release",
    changes: [
      "Hold ⌥ to dictate into any app, with Yappy's own speech model.",
      "The model downloads once on first run, then works offline.",
    ],
  },
];

const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
export const shortDate = (iso: string) => `${months[Number(iso.slice(5, 7)) - 1]} ${Number(iso.slice(8, 10))}`;
