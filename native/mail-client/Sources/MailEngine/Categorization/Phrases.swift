import Foundation

/// Normalized words and phrases that match at the start of a word, in English and Czech. Two weak
/// phrases say as much as one strong phrase.
struct Phrases: Sendable {
  let strong, weak: [String]

  init(strong: [String], weak: [String]) {
    self.strong = strong.map { " " + $0 }
    self.weak = weak.map { " " + $0 }
  }

  func score(_ text: String) -> Int {
    strong.count(where: text.contains) * 2 + weak.count(where: text.contains)
  }

  /// Lowercase words without diacritics, each between spaces, with every number as 0.
  static func normalized(_ value: String) -> String {
    var result = " "
    for scalar in value.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
    ).unicodeScalars {
      if ("0"..."9").contains(scalar) {
        if result.last != "0" { result.append("0") }
      } else if scalar.properties.isAlphabetic || scalar == "%" {
        result.unicodeScalars.append(scalar)
      } else if scalar != "'" && scalar != "’" && result.last != " " {
        result.append(" ")
      }
    }
    if result.last != " " { result.append(" ") }
    return result
  }

  static let replies = [" re ", " odp ", " aw ", " sv "]

  /// In a sender's name, or in the address before the @.
  static let senders = [
    " noreply", " no reply", " donotreply", " do not reply", " notif", " alert", " mailer",
    " monitoring", " security", " support", " service", " customer", " info ", " billing",
    " receipt", " invoice", " order", " shipping", " returns", " booking", " reserv", " newsletter",
    " news ", " marketing", " promo", " deals", " offers", " rewards", " events", " update",
    " calendar", " automated", " system", " webmaster", " postmaster", " account", " team ",
    " store", " shop", " subscri", " upozorneni", " bezpecnost", " objednavk", " faktur",
    " rezervace", " expedice", " novinky", " akce", " vernost", " kalendar", " podpora", " checkin",
  ]

  static let bulkHosts: Set = [
    "e", "em", "email", "emails", "list", "lists", "mailer", "mailing", "marketing", "news",
    "newsletter", "newsletters", "notifications", "updates",
  ]

  static let notices = [
    " reset your password", " password reset", " verification code", " security code",
    " new sign in", " new login", " out of office", " undeliverable", " delivery status notif",
    " shared a document with you", " shared a file with you", " trade confirmation",
    " obnoveni hesla", " overovaci kod", " nove prihlaseni", " automaticka odpoved",
    " sdili dokument", " sdili soubor",
  ]

  static let automatic = [
    " automated message", " automated e mail", " automated email", " automatically generated",
    " do not reply to this", " please do not reply", " automaticka zprava", " neodpovidejte na",
  ]

  static let bulk = [
    " unsubscribe", " opt out", " view this email in your browser", " view in browser",
    " email preferences", " you are subscribed", " youre subscribed", " odhlasit odber",
    " odhlaste se z odberu", " odhlasit se z odberu", " zobrazit v prohlizeci",
  ]

  static let orders = Phrases(
    strong: [
      "order confirm", "order has shipped", "order has been", "order is confirmed",
      "order delivery", "your order", "thank you for your order", "thanks for your order",
      "thank you for ordering", "thank you for shopping", "thank you for your purchase",
      "order number", "past due invoice", "invoice due", "invoice for your", "invoice requires",
      "attached invoice", "received your payment",
      "your invoice", "your receipt", "receipt for your", "e ticket receipt",
      "itinerary and receipt",
      "purchase confirmation", "payment received", "payment confirmation", "payment failed",
      "payment was declined", "payment is due", "your payment", "your refund", "your package",
      "your parcel", "package is on its way", "out for delivery", "has been delivered",
      "tracking number", "booking confirmation", "reservation confirmation", "renewal reminder",
      "potvrzeni objednavky", "vase objednavka", "vasi objednavku", "dekujeme za objednavku",
      "objednavka c", "objednavku c", "potvrzeni platby", "platba prijata", "platba se nezdarila",
      "vase zasilka", "vasi zasilku", "zasilka je na ceste", "cislo zasilky", "vraceni penez",
      "vraceni platby", "vratili jsme", "potvrzeni rezervace", "zasilame fakturu",
      "prijali jsme platbu",
    ],
    weak: [
      "invoice", "receipt", "refund", "shipment", "shipped", "order 0", "total charged",
      "amount due", "faktur", "uctenk", "balik", "zaplaceno", "zasilk", "splatn",
      "order ", "payment", "delivery", "delivered", "dispatched", "on its way", "arriving",
      "charged", "purchase", "paid", "cancelled", "ready for pickup", "ready to collect",
      "return label", "subscription renew", "objednav", "platb", "dorucen", "doruci", "odeslan",
      "vyzvednut", "storno", "reklamac", "doklad", "uhrad", "predplatn", "castk",
    ])

  static let flights = Phrases(
    strong: [
      "e ticket", "eticket", "e tkt", "boarding pass", "flight itinerary", "travel itinerary",
      "passenger itinerary", "flight purchase", "flight confirmation", "check in for flight",
      "change to your flight", "your upcoming flight", "seat upgrade", "elite upgrade",
      "palubni vstupenk", "palubni listek", "letenk", "odbaveni na let", "zmena letoveho radu",
      "cas odletu", "vas let",
    ],
    weak: [
      "itinerary", "flight", "airline", "airways", "departure", "boarding", "gate", "nonstop",
      "schedule change", "check in", "outbound", "odlet", "letu ", "let ", "letist",
      "your trip", "fly ", "flying", "terminal", "passenger", "booking reference", "layover",
      "baggage", "letov", "cestujici", "zavazadl", "odbaven", "zpozden", "itinerar",
    ])

  static let invites = Phrases(
    strong: [
      "youre invited", "you are invited", "cordially invited", "invites you", "has invited you",
      "like to invite you", "pleased to invite you", "invite you to", "hereby invited", "rsvp",
      "save the date", "hold the date", "please confirm your attendance", "hope you can join",
      "please join us", "join us for", "please attend", "like to join me",
      "calendar entry invitation",
      "zveme vas", "vas zve na", "zvu te", "zvu vas", "pozvanka", "potvrdte ucast",
      "potvrzeni ucasti", "ulozte si datum", "nesel bys se mnou",
      "nesla bys se mnou",
    ],
    weak: [
      "invitation", "invite", "party", "webinar", "reception", "planning a", "reply by",
      "please confirm", "let me know if you can", "it would be great if you could come", "oslav",
      "pozvani", "prijdes",
      "join us", "join me", "come along", "come over", "are you free", "would you like to",
      "love to see you", "attend", "accept or decline", "birthday", "wedding", "housewarming",
      "dinner", "lunch", "drinks", "picnic", "barbecue", "get together", "celebrat", "ceremony",
      "you can make it", "zucastn", "ucast", "narozenin", "svatb", "vecer", "obed", "grilov",
      "setkani", "schuzk", "pridej", "prijd", "dorazis", "mas cas", "pozvat", "dej mi vedet",
    ])

  static let promotions = Phrases(
    strong: [
      "0% off", "newsletter", "coupon", "promo code", "discount code", "free shipping", "shop now",
      "limited time", "biggest sale", "sale ends", "special offer", "clearance", "weekly digest",
      "daily digest", "introducing our", "in this issue", "loyalty balance", "live webinar",
      "free webinar", "headlines", "sleva", "slevu", "slevy", "vyprodej", "slevovy kod",
      "doprava zdarma", "vernostni", "bezplatnem webinari", "predstavujeme", "nova kolekce",
    ],
    weak: [
      "deals", "sale", "save up to", "offer", "discount", "promotion", "digest", "weekly", "daily",
      "issue", "edition", "latest news", "points", "nabidk", "novinky", "tyden v", "freebies",
      "subscribe", "win ",
      "exclusive", "new arrivals", "just landed", "best sellers", "free trial", "dont miss",
      "last chance", "black friday", "gift", "reward", "roundup", "top stories", "read more",
      "this week", "our latest", "akci", "zdarma", "exkluzivn", "posledni sance", "darek",
      "odmen", "novinka", "clanky", "tento tyden",
    ])
}
