#!/usr/bin/env python3
"""
build_english_top3000.py — Generates Caffee/Resources/english-top-3000.txt:
a clean, frequency-ranked list of 3,000 most common everyday & modern-tech
English words (excluding proper nouns, acronyms, and non-dictionary tokens).

Sources (all local & reproducible):
  - Caffee/Resources/caffee-vi-en.cflm (corpus unigram frequencies from Leipzig EN News)
  - /usr/share/dict/web2 & /usr/share/dict/propernames (standard macOS English lexicon)
  - Curated everyday/tech vocabulary commonly typed alongside Vietnamese on macOS
"""

import struct
from pathlib import Path

# Real everyday 2-letter English words (exclude state codes, chemical symbols, initials)
ALLOWED_TWO_LETTER = {
    "am", "an", "as", "at", "be", "by", "do", "go", "he", "hi",
    "if", "in", "is", "it", "me", "my", "no", "of", "oh", "ok",
    "on", "or", "so", "to", "up", "us", "we",
}

# News proper names, places, sports figures, and non-everyday words that also appear
# as obscure lowercase entries in Webster's 2nd (e.g. "harry" verb, "warren" burrow,
# "sierra" ridge, "ross" bark, "jeff" rope, "barry" heraldic, "hart" deer, etc.)
EXCLUDED_PROPER_OR_NOISE = {
    # People / surnames frequent in news
    "harry", "ross", "jeff", "jerry", "perry", "terry", "larry", "barry", "morris",
    "warren", "holmes", "hart", "forbes", "florence", "fisher", "harrison", "morrison",
    "torres", "messi", "jessica", "boris", "laura", "mary", "lee", "maya", "jamie",
    "jake", "julian", "karen", "rafael", "pete", "john", "paul", "george", "james",
    "david", "michael", "chris", "mark", "alex", "ryan", "adam", "ben", "dan", "sam",
    "tom", "tim", "jim", "bob", "joe", "ray", "roy", "jay", "max", "leo", "eli",
    "ian", "ron", "don", "ken", "ted", "ned", "hal", "gus", "pat", "kim", "amy",
    "ann", "sue", "eve", "joy", "may", "kay", "fay", "meg", "pam", "sal", "val",
    "williams", "jones", "brown", "davis", "miller", "wilson", "moore", "taylor",
    "anderson", "thomas", "jackson", "harris", "martin", "thompson", "garcia",
    "martinez", "robinson", "clark", "rodriguez", "lewis", "walker", "hall", "allen",
    "king", "wright", "scott", "hill", "adams", "baker", "nelson", "carter",
    "mitchell", "roberts", "turner", "phillips", "campbell", "parker", "evans",
    "edwards", "collins", "stewart", "sanchez", "rogers", "reed", "cook", "morgan",
    "bell", "murphy", "bailey", "rivera", "cooper", "richardson", "cox", "howard",
    "ward", "peterson", "gray", "ramirez", "watson", "brooks", "kelly", "sanders",
    "bennett", "wood", "barnes", "henderson", "coleman", "jenkins", "powell",
    "patterson", "hughes", "flores", "washington", "butler", "simmons", "foster",
    "gonzales", "bryant", "alexander", "russell", "griffin", "diaz", "hayes",
    "myers", "ford", "hamilton", "graham", "sullivan", "wallace", "woods", "cole",
    "west", "jordan", "owens", "reynolds", "ellis", "gibson", "mcdonald", "cruz",
    "marshall", "ortiz", "gomez", "murray", "freeman", "wells", "webb", "simpson",
    "stevens", "tucker", "porter", "hunter", "hicks", "crawford", "henry", "boyd",
    "mason", "morales", "kennedy", "dixon", "ramos", "reyes", "burns", "gordon",
    "shaw", "rice", "robertson", "hunt", "daniels", "palmer", "mills", "nichols",
    "grant", "knight", "ferguson", "rose", "stone", "hawkins", "dunn", "perkins",
    "hudson", "spencer", "gardner", "stephens", "payne", "pierce", "berry",
    "matthews", "arnold", "wagner", "willis", "watkins", "olson", "carroll",
    "duncan", "snyder", "cunningham", "bradley", "lane", "andrews", "ruiz",
    "harper", "fox", "riley", "armstrong", "carpenter", "weaver", "greene",
    "lawrence", "elliott", "chavez", "sims", "austin", "peters", "kelley",
    "franklin", "lawson", "fields", "gutierrez", "schmidt", "carr", "vasquez",
    "castillo", "wheeler", "chapman", "oliver", "montgomery", "richards",
    "williamson", "johnston", "banks", "meyer", "bishop", "mccoy", "howell",
    "alvarez", "morrison", "hansen", "fernandez", "garza", "harvey", "little",
    "burton", "stanley", "nguyen", "jacobs", "reid", "fuller", "lynch", "dean",
    "gilbert", "garrett", "romero", "welch", "larson", "frazier", "burke",
    "hanson", "mendoza", "moreno", "bowman", "medina", "fowler", "brewer",
    "hoffman", "carlson", "silva", "pearson", "holland", "douglas", "fleming",
    "jensen", "vargas", "byrd", "davidson", "hopkins", "terry", "herrera",
    "wade", "soto", "walters", "curtis", "neal", "caldwell", "lowe", "jennings",
    "barnett", "graves", "jimenez", "horton", "shelton", "barrett", "obrien",
    "castro", "sutton", "gregory", "mckinney", "lucas", "miles", "craig",
    "rodriquez", "chambers", "holt", "lambert", "fletcher", "watts", "bates",
    "hale", "rhodes", "pena", "beck", "newman", "haynes", "mcdaniel", "mendez",
    "bush", "vaughn", "parks", "dawson", "santiago", "norris", "hardy", "steele",
    "curry", "powers", "schultz", "barker", "guzman", "page", "munoz", "ball",
    "keller", "chandler", "weber", "leonard", "walsh", "lyons", "ramsey", "wolfe",
    "schneider", "mullins", "benson", "sharp", "bowen", "daniel", "barber",
    "cummings", "hines", "baldwin", "griffith", "valdez", "hubbard", "salazar",
    "reeves", "warner", "stevenson", "burgess", "santos", "tate", "cross",
    "garner", "mann", "mack", "moss", "thornton", "dennis", "mcgee", "farmer",
    "delgado", "aguilar", "vega", "glover", "manning", "cohen", "harmon",
    "rodgers", "robbins", "newton", "todd", "blair", "higgins", "ingram",
    "reese", "cannon", "strickland", "townsend", "potter", "goodwin", "walton",
    "rowe", "hampton", "ortega", "patton", "swanson", "joseph", "francis",
    "goodman", "maldonado", "yates", "becker", "erickson", "hodges", "rios",
    "conner", "adkins", "webster", "norman", "malone", "hammond", "flowers",
    "cobb", "moody", "quinn", "blake", "maxwell", "pope", "floyd", "osborne",
    "mccarthy", "guerrero", "lindsey", "estrada", "sandoval", "gibbs", "tyler",
    "gross", "fitzgerald", "stokes", "doyle", "sherman", "saunders", "wise",
    "colon", "gill", "alvarado", "greer", "padilla", "simon", "waters", "nunez",
    "ballard", "schwartz", "mcbride", "houston", "christensen", "klein", "pratt",
    "briggs", "parsons", "mclaughlin", "zimmerman", "french", "buchanan", "moran",
    "copeland", "roy", "pittman", "brady", "mccormick", "holloway", "brock",
    "poole", "frank", "logan", "owen", "bass", "marsh", "drake", "wong",
    "jefferson", "park", "morton", "abbott", "sparks", "patrick", "norton",
    "huff", "clayton", "massey", "lloyd", "figueroa", "carson", "bowers",
    "roberson", "barton", "tran", "lamb", "harrington", "casey", "boone",
    "cortez", "clarke", "mathis", "singleton", "wilkins", "cain", "bryan",
    "underwood", "hogan", "mckenzie", "collier", "luna", "phelps", "mcguire",
    "allison", "bridges", "wilkerson", "nash", "summers", "atkins",
    # Places / nationalities / organizations / noise
    "paris", "russia", "russian", "massachusetts", "sierra", "fifa", "sars",
    "wwe", "www", "usa", "uk", "eu", "un", "nyc", "los", "las", "san", "del",
    "des", "von", "van", "der", "den", "lebanon", "kuwait", "jerusalem", "indiana",
    "portland", "london", "tokyo", "berlin", "madrid", "rome", "china", "chinese",
    "japan", "japanese", "india", "indian", "france", "german", "germany", "spain",
    "spanish", "italy", "italian", "brazil", "mexico", "canada", "canadian",
    "australia", "australian", "africa", "african", "asia", "asian", "europe",
    "european", "america", "american", "british", "english", "england", "scotland",
    "ireland", "irish", "israel", "israeli", "iran", "iraq", "syria", "egypt",
    "turkey", "greece", "greek", "poland", "polish", "sweden", "norway", "denmark",
    "dutch", "swiss", "austria", "belgium", "texas", "california", "florida",
    "virginia", "georgia", "ohio", "michigan", "illinois", "chicago", "boston",
    "seattle", "miami", "dallas", "atlanta", "denver", "detroit", "phoenix",
    "brooklyn", "manhattan", "hollywood", "oxford", "cambridge", "harvard",
    "stanford", "yale", "mit", "nasa", "fbi", "cia", "bbc", "cnn", "nba", "nfl",
    "mlb", "nhl", "ufc", "f1", "dna", "rna", "hiv", "gdp", "ceo", "cfo", "cto",
    "didn", "doesn", "don", "isn", "aren", "wasn", "weren", "haven", "hasn",
    "hadn", "won", "wouldn", "couldn", "shouldn", "mustn", "ain", "ll", "ve", "re",
}

# Re-allow genuine everyday English words that happen to also be surnames
FORCE_COMMON_ENGLISH = {
    "brown", "white", "black", "green", "gray", "king", "young", "hall", "hill",
    "wood", "woods", "stone", "rose", "bell", "cook", "park", "parks", "page",
    "ball", "cross", "wise", "sharp", "long", "little", "short", "high", "low",
    "west", "east", "north", "south", "may", "march", "april", "june", "july",
    "august", "mark", "bill", "jack", "ray", "joy", "hope", "grace", "faith",
    "love", "rich", "poor", "free", "wild", "warm", "cool", "cold", "fast",
    "last", "past", "best", "next", "first", "good", "fine", "kind", "nice",
    "sure", "true", "real", "full", "deep", "wide", "hard", "soft", "dark",
    "light", "bright", "clean", "clear", "close", "open", "early", "late",
    "soon", "often", "never", "ever", "always", "still", "just", "only", "also",
    "well", "better", "much", "more", "most", "less", "least", "many", "few",
    "some", "any", "all", "both", "each", "every", "other", "another", "such",
    "same", "own", "new", "old", "big", "small", "large", "great", "major",
    "minor", "main", "chief", "prime", "basic", "simple", "easy", "heavy",
    "strong", "weak", "safe", "busy", "ready", "happy", "sorry", "angry",
    "afraid", "alone", "alive", "dead", "sick", "tired", "sweet", "fresh",
    "dry", "wet", "hot", "empty", "wrong", "right", "left", "straight", "round",
    "flat", "square", "thin", "thick", "tall", "slow", "quick", "quiet", "loud",
    "cheap", "fair", "rare", "pure", "raw", "odd", "even", "extra", "super",
    "fox", "wolf", "bear", "deer", "bird", "fish", "duck", "swan", "bull",
    "lamb", "calf", "goat", "frog", "worm", "bee", "ant", "fly", "bug", "bat",
    "cat", "dog", "cow", "pig", "hen", "rat", "owl", "pet", "paw", "fur",
    "tail", "wing", "horn", "bone", "skin", "hair", "head", "face", "eye",
    "ear", "nose", "lip", "chin", "neck", "arm", "hand", "foot", "feet", "leg",
    "knee", "toe", "back", "body", "soul", "mind", "heart", "blood", "brain",
    "nerve", "lung", "chest", "waist", "hip", "palm", "thumb", "tooth", "teeth",
    "reed", "moss", "bush", "tree", "leaf", "root", "stem", "seed", "bark",
    "branch", "flower", "flowers", "grass", "weed", "fern", "pine", "oak",
    "palm", "berry", "apple", "pear", "plum", "peach", "grape", "lemon", "lime",
    "mango", "melon", "olive", "onion", "corn", "rice", "wheat", "bean", "pea",
    "nut", "salt", "sugar", "milk", "cream", "butter", "cheese", "bread",
    "cake", "pie", "soup", "salad", "meat", "beef", "pork", "steak", "bacon",
    "egg", "tea", "coffee", "juice", "beer", "wine", "water", "ice", "soda",
    "ford", "lane", "road", "path", "way", "street", "bridge", "port", "dock",
    "pier", "bay", "cape", "coast", "shore", "beach", "sand", "rock", "cliff",
    "cave", "peak", "ridge", "slope", "field", "fields", "farm", "barn", "mill",
    "mills", "mine", "well", "wells", "pond", "lake", "river", "stream", "creek",
    "brook", "spring", "falls", "marsh", "swamp", "forest", "jungle", "desert",
    "valley", "island", "ocean", "sea", "wave", "tide", "wind", "rain", "snow",
    "hail", "frost", "fog", "mist", "cloud", "storm", "flood", "fire", "flame",
    "smoke", "ash", "dust", "mud", "clay", "soil", "dirt", "gold", "silver",
    "iron", "steel", "copper", "brass", "lead", "tin", "zinc", "glass", "cloth",
    "silk", "wool", "cotton", "linen", "leather", "paper", "card", "board",
    "brick", "tile", "paint", "glue", "tape", "rope", "cord", "wire", "chain",
    "hook", "nail", "screw", "bolt", "pin", "clip", "ring", "band", "belt",
    "strap", "lock", "key", "knob", "handle", "lever", "wheel", "gear", "axle",
    "pipe", "tube", "hose", "pump", "valve", "tank", "drum", "box", "case",
    "bag", "sack", "pack", "pouch", "purse", "wallet", "trunk", "chest", "tray",
    "dish", "plate", "bowl", "cup", "mug", "jug", "jar", "pot", "pan", "lid",
    "fork", "knife", "spoon", "lamp", "bulb", "candle", "match", "clock",
    "watch", "mirror", "comb", "brush", "soap", "towel", "sheet", "pillow",
    "quilt", "rug", "mat", "chair", "stool", "bench", "couch", "sofa", "table",
    "desk", "shelf", "rack", "stand", "frame", "door", "gate", "fence", "wall",
    "roof", "floor", "stair", "step", "porch", "yard", "lawn", "garden", "room",
    "rooms", "bath", "pool", "gym", "shop", "store", "mall", "mart", "bar",
    "pub", "cafe", "inn", "hotel", "motel", "bank", "post", "court", "jail",
    "camp", "base", "fort", "tower", "dome", "arch", "tent", "hut", "cabin",
    "villa", "house", "home", "flat", "loft", "attic", "cellar", "garage",
    "grant", "grants", "knight", "bishop", "pope", "queen", "prince", "duke",
    "lord", "lady", "sir", "madam", "boss", "chief", "clerk", "guard", "guide",
    "scout", "pilot", "driver", "rider", "runner", "walker", "swimmer", "singer",
    "dancer", "actor", "writer", "author", "poet", "artist", "painter", "baker",
    "butcher", "barber", "tailor", "farmer", "hunter", "fisher", "miner",
    "mason", "weaver", "potter", "carpenter", "plumber", "lawyer", "judge",
    "doctor", "nurse", "nurses", "dentist", "vet", "coach", "player", "winner",
    "loser", "leader", "member", "partner", "owner", "buyer", "seller", "maker",
    "worker", "helper", "server", "host", "hosts", "guest", "friend", "enemy",
    "peer", "mate", "buddy", "pal", "guy", "guys", "man", "men", "woman",
    "women", "boy", "girl", "kid", "child", "baby", "teen", "adult", "elder",
    "parent", "father", "mother", "dad", "mom", "son", "sister", "brother",
    "uncle", "aunt", "cousin", "niece", "nephew", "spouse", "wife", "husband",
    "bride", "groom", "twin", "hero", "saint", "angel", "ghost", "witch",
    "giant", "dwarf", "elf", "fairy", "dragon", "monster",
    "bass", "drum", "flute", "harp", "horn", "organ", "piano", "violin", "guitar",
    "song", "songs", "tune", "note", "chord", "beat", "rhythm", "tone", "pitch",
    "voice", "sound", "noise", "echo", "buzz", "hum", "hiss", "bang", "boom",
    "crash", "snap", "pop", "tap", "click", "tick", "ring", "chime", "roar",
    "bark", "meow", "purr", "chirp", "tweet", "hiss", "growl", "howl", "cry",
    "sob", "sigh", "gasp", "yawn", "cough", "sneeze", "laugh", "smile", "grin",
    "frown", "wink", "blink", "stare", "gaze", "peek", "peer", "glance",
    "wade", "chase", "hunt", "flee", "rush", "dash", "dart", "leap", "jump",
    "hop", "skip", "trip", "trips", "slip", "slide", "glide", "drift", "float",
    "sink", "swim", "dive", "sail", "row", "steer", "drive", "ride", "fly",
    "soar", "land", "park", "stop", "halt", "pause", "wait", "stay", "rest",
    "sleep", "nap", "doze", "wake", "rise", "stand", "sit", "kneel", "bow",
    "lean", "bend", "fold", "twist", "turn", "turns", "spin", "roll", "flip",
    "toss", "throw", "cast", "pitch", "fling", "hurl", "drop", "fall", "drop",
    "catch", "grab", "grip", "hold", "keep", "save", "store", "pack", "wrap",
    "tie", "bind", "knot", "link", "join", "merge", "mix", "blend", "stir",
    "shake", "beat", "whip", "pour", "spill", "drip", "leak", "drain", "soak",
    "wash", "rinse", "scrub", "wipe", "rub", "polish", "wax", "oil", "grease",
    "cook", "bake", "roast", "grill", "fry", "boil", "steam", "stew", "brew",
    "chop", "slice", "dice", "peel", "core", "mash", "grind", "crush", "smash",
    "crack", "split", "tear", "rip", "cut", "trim", "clip", "snip", "saw",
    "carve", "drill", "bore", "dig", "plow", "sow", "plant", "grow", "bloom",
    "pick", "pluck", "reap", "mow", "rake", "sweep", "mop", "dust", "clean",
    "mend", "patch", "fix", "fixed", "fixes", "fixing", "heal", "cure", "treat",
    "care", "help", "aid", "assist", "serve", "feed", "nurse", "guard", "shield",
    "defend", "fight", "battle", "war", "raid", "siege", "shoot", "fire", "aim",
    "hit", "hits", "strike", "punch", "kick", "slap", "bite", "sting", "burn",
    "burns", "hurt", "harm", "wound", "kill", "slay", "die", "rot", "fade",
    "melt", "freeze", "thaw", "boil", "evaporate", "glow", "shine", "gleam",
    "flash", "spark", "sparks", "blink", "dim", "shade", "shadow", "dark",
    "curry", "rice", "stew", "gravy", "sauce", "spice", "herb", "mint", "sage",
    "thyme", "basil", "clove", "ginger", "pepper", "chili", "garlic", "honey",
    "jam", "jelly", "syrup", "candy", "gum", "fudge", "donut", "waffle", "toast",
    "bun", "roll", "loaf", "crust", "crumb", "snack", "feast", "meal", "lunch",
    "dinner", "supper", "brunch", "picnic", "buffet",
    "gross", "net", "tax", "fee", "fees", "fine", "fines", "fare", "toll",
    "rent", "loan", "loans", "debt", "bond", "stock", "share", "fund", "trust",
    "asset", "assets", "cost", "costs", "price", "value", "worth", "wage",
    "pay", "pays", "paid", "cash", "coin", "bill", "check", "draft", "order",
    "trade", "deal", "sale", "sales", "bid", "offer", "offers", "offered",
    "offering", "profit", "loss", "losses", "gain", "gains", "risk", "risks",
    "rate", "rates", "ratio", "scale", "range", "scope", "limit", "cap", "quota",
    "sum", "total", "count", "score", "rank", "grade", "level", "tier", "stage",
    "phase", "step", "steps", "round", "cycle", "loop", "span", "term", "terms",
    "date", "time", "hour", "week", "month", "year", "era", "age", "epoch",
    "noon", "dawn", "dusk", "night", "today", "tomorrow", "yesterday",
    "yes", "yeah", "nope", "okay", "please", "thanks", "thank", "sorry", "hello",
    "hey", "bye", "cheers", "welcome", "pardon", "excuse",
    "powers", "waters", "woods", "banks", "fields", "burns", "mills", "wells",
    "sparks", "parks", "flowers", "grants", "cross", "wise", "gross", "bass",
    "reed", "moss", "bush", "stone", "rose", "bell", "cook", "park", "page",
    "ball", "sharp", "short", "long", "little", "young", "white", "black",
    "brown", "green", "gray", "king", "hall", "hill", "west", "fox", "ford",
    "lane", "hunter", "fisher", "baker", "barber", "farmer", "mason", "potter",
    "weaver", "carpenter", "knight", "bishop", "pope", "curry", "berry", "wade",
    "foster", "butler", "porter", "tucker", "walker", "turner", "cooper",
    "parker", "carter", "miller", "taylor", "clark", "wright", "smith", "rogers",
    "ward", "cox", "price", "bennett", "barnes", "cole", "rice", "hunt", "grant",
    "payne", "pierce", "frank", "dean", "lynch", "carr", "marsh", "drake",
    "lamb", "casey", "summers", "winters", "springs", "falls", "powers", "waters",
    "woods", "banks", "fields", "burns", "mills", "wells", "sparks", "parks",
    "flowers", "grants", "cross", "wise", "gross", "bass", "reed", "moss",
    "bush", "stone", "rose", "bell", "cook", "park", "page", "ball", "sharp",
}

# Essential modern everyday, office & developer English words frequently typed in Telex
CURATED_ESSENTIAL_ENGLISH = {
    "fix", "fixed", "fixes", "fixing", "hotfix", "bug", "bugs", "debug", "debugger",
    "for", "from", "of", "off", "offline", "online", "on", "in", "is", "it", "its",
    "as", "at", "or", "if", "us", "we", "he", "she", "they", "you", "me", "my",
    "her", "his", "our", "your", "their", "this", "that", "these", "those",
    "here", "there", "where", "when", "what", "which", "who", "whom", "whose",
    "why", "how", "was", "were", "are", "been", "being", "have", "has", "had",
    "do", "does", "did", "done", "doing", "go", "goes", "went", "gone", "going",
    "get", "gets", "got", "getting", "say", "says", "said", "saying",
    "see", "sees", "saw", "seen", "seeing", "seem", "seems", "seemed",
    "pass", "passed", "passes", "passing", "password", "passwords", "passenger", "passengers",
    "less", "lesson", "lessons", "miss", "missed", "misses", "missing", "mission",
    "loss", "losses", "boss", "mess", "message", "messages", "mass", "massive",
    "kiss", "toss", "class", "classes", "classic", "glass", "grass", "press",
    "pressed", "stress", "dress", "guess", "bless", "chess", "cross", "gross",
    "access", "address", "addresses", "process", "processes", "success", "successful",
    "progress", "express", "session", "sessions", "discussion", "discuss", "dismiss",
    "issue", "issues", "issued", "tissue", "asset", "assets", "assess", "assessment",
    "assign", "assigned", "assist", "assistant", "assistance", "associate", "associated",
    "association", "assume", "assumed", "assure", "essential", "possible", "possibly",
    "impossible", "necessary", "necessarily", "office", "offices", "officer", "officers",
    "official", "officials", "officially", "offer", "offers", "offered", "offering",
    "effort", "efforts", "effect", "effects", "effective", "effectively", "affect",
    "affected", "different", "difference", "difficult", "difficulty", "coffee",
    "traffic", "suffer", "suffered", "suffering", "buffer", "stuff", "staff", "stiff",
    "offense", "offensive", "defense", "defensive", "reference", "preference", "conference",
    "current", "currently", "correct", "correctly", "error", "errors", "mirror",
    "horror", "terror", "borrow", "narrow", "arrow", "tomorrow", "sorry", "worry",
    "worried", "hurry", "carry", "carried", "carrying", "marry", "married", "marriage",
    "arrive", "arrived", "arrival", "arrest", "arrested", "arrange", "arranged", "array",
    "surround", "surrounding", "territory", "corruption", "warranty", "currency",
    "add", "added", "adding", "addition", "additional", "odd", "sudden", "suddenly",
    "hidden", "middle", "wedding", "ladder", "padding", "logging", "tagging", "mapping",
    "shipping", "shopping", "stopping", "dropping", "stepping", "wrapping", "running",
    "winning", "planning", "getting", "setting", "settings", "better", "letter", "matter",
    "pattern", "battery", "button", "bottom", "cotton", "cannot", "channel", "annual",
    "manner", "banner", "dinner", "winner", "inner", "follow", "yellow", "hollow", "allow",
    "apple", "apply", "happy", "appear", "approve", "approved", "approach", "appreciate",
    "opposite", "opportunity", "happen", "happened", "supply", "support", "upper",
    "summary", "comment", "comments", "command", "commands", "common", "commit", "commits",
    "connect", "collect", "college", "million", "billion", "village", "account", "accounts",
    "first", "just", "fast", "last", "past", "cast", "post", "posts", "host", "hosts",
    "cost", "costs", "lost", "most", "must", "list", "test", "tests", "tested", "testing",
    "best", "rest", "west", "east", "trust", "coast", "boost", "exist", "exists",
    "far", "for", "fur", "bar", "car", "jar", "par", "tar", "war", "star", "per",
    "sir", "air", "fair", "hair", "pair", "chair", "stair", "near", "dear", "fear",
    "gear", "hear", "year", "bear", "wear", "tear", "clear", "door", "poor", "floor",
    "more", "core", "store", "score", "before", "after", "over", "under", "other",
    "order", "water", "paper", "power", "tower", "lower", "flower", "shower", "answer",
    "browser", "window", "windows", "server", "client", "folder", "folders", "file", "files",
    "code", "pull", "push", "merge", "branch", "clone", "fetch", "diff", "patch",
    "deploy", "deployed", "deployment", "build", "built", "building", "release", "version",
    "update", "updated", "updates", "upgrade", "download", "upload", "install", "config",
    "feature", "features", "review", "reviewed", "check", "checked", "checking",
    "email", "emails", "mail", "inbox", "reply", "forward", "attach", "attachment",
    "link", "links", "chat", "call", "meeting", "meetings", "schedule", "calendar",
    "project", "projects", "task", "tasks", "ticket", "sprint", "backlog", "roadmap",
    "milestone", "demo", "draft", "ready", "pending", "active", "start", "stop",
    "restart", "reset", "refresh", "reload", "clear", "clean", "sync", "load", "save",
    "saved", "export", "import", "backup", "restore", "copy", "paste", "undo", "redo",
    "search", "filter", "sort", "grid", "card", "modal", "sheet", "popup", "menu", "tab",
    "input", "form", "forms", "field", "label", "badge", "icon", "theme", "dark", "light",
    "font", "color", "style", "layout", "width", "height", "margin", "padding", "border",
    "text", "string", "number", "map", "set", "object", "value", "type", "data",
    "info", "status", "state", "event", "events", "hook", "callback", "handler",
    "request", "requests", "response", "header", "footer", "body", "payload", "endpoint",
    "route", "router", "proxy", "gateway", "socket", "stream", "chunk", "frame", "port",
    "domain", "root", "local", "remote", "cloud", "edge", "region", "cache", "query",
    "queries", "schema", "table", "index", "token", "tokens", "login", "logout", "signup",
    "secret", "admin", "user", "users", "profile", "role", "permission", "policy", "scope",
    "option", "options", "flag", "flags", "script", "scripts", "terminal", "shell",
    "worker", "thread", "queue", "lock", "memory", "leak", "crash", "warning", "warnings",
    "soon", "moon", "noon", "room", "rooms", "boom", "zoom", "tool", "pool", "cool",
    "fool", "food", "good", "wood", "mood", "hood", "book", "look", "took", "cook",
    "foot", "boot", "root", "loop", "keep", "deep", "feet", "meet", "need", "seed",
    "feed", "feel", "free", "tree", "trees", "three", "agree", "degree", "fee", "fees",
    "bee", "bees", "beer", "deer", "beef", "roof", "troops", "oops",
    "use", "uses", "used", "using", "basis", "versus", "virus", "focus", "bonus",
    "plus", "thus", "bus", "gas", "yes", "box", "fox", "tax", "wax", "mix", "six",
    "next", "exit", "extra", "exam", "example", "taxi", "zero", "zone",
    "turn", "turns", "born", "firm", "firms", "farm", "term", "terms", "warm", "arm",
    "runs", "guns", "fans", "loans", "puts", "cuts", "hits", "fits", "bits", "sets",
    "lets", "nets", "pets", "dots", "lots", "pots", "cats", "hats", "bats", "rats",
    "mats", "days", "ways", "pays", "guys", "eyes", "keys", "boys", "toys", "ties",
    "lies", "dies", "pies", "pieces", "horse", "sofa", "major", "minor", "gene",
    "manga", "nurses", "trips", "now", "how", "low", "row", "bow", "cow", "own",
    "down", "town", "show", "know", "grow", "flow", "slow", "throw", "below", "new",
    "few", "news", "view", "saw", "law", "raw", "draw", "work", "word", "world",
    "worth", "would", "could", "should", "will", "with", "without", "within", "while",
    "wait", "want", "write", "wrong", "week", "wide", "wife", "wild", "wind", "wine",
    "wing", "wire", "wish", "wall", "walk", "warn", "wash", "watch", "wave", "weak",
    "wear", "weather", "web", "weight", "welcome", "wet", "wheel", "whole", "winter",
    "woman", "women", "wonder", "wound", "wrap", "writer",
}


def load_cflm_english_frequencies(cflm_path: Path) -> dict[str, float]:
    data = cflm_path.read_bytes()
    magic, ver, vocab, bi, tri, pool = struct.unpack_from("<4sIIIII", data, 0)
    assert magic == b"CFLM" and ver == 1
    prob_min, prob_scale, _, _, _ = struct.unpack_from("<fffff", data, 24)
    off_start = 64
    flags_start = off_start + (vocab + 1) * 4
    pool_start = (flags_start + vocab + 3) & ~3
    unigram_start = (pool_start + pool + 3) & ~3
    offsets = struct.unpack_from(f"<{vocab + 1}I", data, off_start)
    flags = data[flags_start : flags_start + vocab]

    en_freq: dict[str, float] = {}
    for i in range(3, vocab):
        if not (flags[i] & 2):  # FLAG_ENGLISH
            continue
        w = data[pool_start + offsets[i] : pool_start + offsets[i + 1]].decode("utf-8")
        if not (w.isascii() and w.isalpha()):
            continue
        q = data[unigram_start + i * 8 + 4]
        lp = prob_min + q * prob_scale
        # Slightly penalize words that are ALSO Vietnamese so Vietnamese corpus frequency
        # doesn't artificially inflate rare English homographs (e.g. "ra", "hay", "hai").
        if flags[i] & 1:
            lp -= 0.45
        en_freq[w] = lp
    return en_freq


def load_macos_dictionaries():
    web2_lower: set[str] = set()
    web2_cap_only: set[str] = set()
    with open("/usr/share/dict/web2", encoding="utf-8") as f:
        for line in f:
            w = line.strip()
            if not w.isalpha():
                continue
            if w.islower():
                web2_lower.add(w)
            elif w[0].isupper() and w[1:].islower():
                web2_cap_only.add(w.lower())
    web2_cap_only -= web2_lower

    proper: set[str] = set()
    with open("/usr/share/dict/propernames", encoding="utf-8") as f:
        for line in f:
            w = line.strip()
            if w.isalpha():
                proper.add(w.lower())
    proper -= web2_lower
    return web2_lower, web2_cap_only, proper


def is_valid_dictionary_english(w: str, web2_lower: set[str]) -> bool:
    if w in web2_lower:
        return True
    if len(w) > 3 and w.endswith("s") and w[:-1] in web2_lower:
        return True
    if len(w) > 4 and w.endswith("es") and w[:-2] in web2_lower:
        return True
    if len(w) > 4 and w.endswith("ies") and (w[:-3] + "y") in web2_lower:
        return True
    if len(w) > 4 and w.endswith("ed"):
        if w[:-2] in web2_lower or w[:-1] in web2_lower:
            return True
        if len(w) > 5 and w[-3] == w[-4] and w[:-3] in web2_lower:
            return True
    if len(w) > 4 and w.endswith("ied") and (w[:-3] + "y") in web2_lower:
        return True
    if len(w) > 5 and w.endswith("ing"):
        if w[:-3] in web2_lower or (w[:-3] + "e") in web2_lower:
            return True
        if len(w) > 6 and w[-4] == w[-5] and w[:-4] in web2_lower:
            return True
    if len(w) > 4 and w.endswith("er"):
        if w[:-2] in web2_lower or w[:-1] in web2_lower:
            return True
        if len(w) > 5 and w[-3] == w[-4] and w[:-3] in web2_lower:
            return True
    if len(w) > 4 and w.endswith("ier") and (w[:-3] + "y") in web2_lower:
        return True
    if len(w) > 5 and w.endswith("est"):
        if w[:-3] in web2_lower or w[:-2] in web2_lower:
            return True
        if len(w) > 6 and w[-4] == w[-5] and w[:-4] in web2_lower:
            return True
    if len(w) > 5 and w.endswith("iest") and (w[:-4] + "y") in web2_lower:
        return True
    if len(w) > 4 and w.endswith("ly") and w[:-2] in web2_lower:
        return True
    if len(w) > 5 and w.endswith("ily") and (w[:-3] + "y") in web2_lower:
        return True
    if len(w) > 5 and w.endswith("ness") and w[:-4] in web2_lower:
        return True
    if len(w) > 5 and w.endswith("ment") and w[:-4] in web2_lower:
        return True
    return False


def main():
    repo = Path(__file__).resolve().parent.parent
    cflm_path = repo / "Caffee" / "Resources" / "caffee-vi-en.cflm"
    out_path = repo / "Caffee" / "Resources" / "english-top-3000.txt"

    en_freq = load_cflm_english_frequencies(cflm_path)
    web2_lower, web2_cap_only, proper = load_macos_dictionaries()

    excluded = EXCLUDED_PROPER_OR_NOISE - FORCE_COMMON_ENGLISH
    candidates: list[tuple[float, str]] = []
    seen: set[str] = set()

    # 1. Include all curated essential modern/everyday words (ranked high)
    for w in sorted(CURATED_ESSENTIAL_ENGLISH):
        if len(w) < 2:
            continue
        if len(w) == 2 and w not in ALLOWED_TWO_LETTER:
            continue
        lp = en_freq.get(w, -4.2) + 1.5  # ensure essential everyday/tech words stay in top 3000
        candidates.append((lp, w))
        seen.add(w)

    # 2. Fill remaining slots up to 3,000 by corpus frequency from clean dictionary English
    for w, lp in en_freq.items():
        if w in seen:
            continue
        if len(w) < 2 or len(w) > 18:
            continue
        if len(w) == 2 and w not in ALLOWED_TWO_LETTER:
            continue
        if w in excluded or w in proper or w in web2_cap_only:
            continue
        if not is_valid_dictionary_english(w, web2_lower):
            continue
        candidates.append((lp, w))
        seen.add(w)

    candidates.sort(key=lambda item: (-item[0], item[1]))
    top_3000 = sorted(w for _, w in candidates[:3000])
    assert len(top_3000) == 3000, f"Expected 3000 words, got {len(top_3000)}"

    out_path.write_text("\n".join(top_3000) + "\n", encoding="utf-8")
    print(f"Wrote {len(top_3000)} words ({out_path.stat().st_size:,} bytes) to {out_path}")


if __name__ == "__main__":
    main()
