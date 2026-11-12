import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// One icon a photo button can show when it has no photo, with its own colour.
public struct PhotoQuickIcon: Hashable, Sendable {
    public let symbol: String
    /// 0xRRGGBB
    public let rgb: UInt32
}

public struct PhotoQuickIconGroup: Sendable {
    public let korean: String
    public let english: String
    public let icons: [PhotoQuickIcon]
}

/// The icon catalogue, grouped the way people think about what they log.
/// The first three of each group stand for it and show while it is folded.
/// Every symbol exists on iOS 16.1, the app's minimum (checked against the
/// system's SF Symbols availability list when the list was generated).
public enum PhotoQuickIcons {
    private static func icons(_ pairs: [(String, UInt32)]) -> [PhotoQuickIcon] {
        pairs.map { PhotoQuickIcon(symbol: $0.0, rgb: $0.1) }
    }

    public static let groups: [PhotoQuickIconGroup] = [
        PhotoQuickIconGroup(korean: "약·건강", english: "Medicine & health", icons: icons([
            ("pills.fill", 0x40C057), ("cross.case.fill", 0xFA5252), ("heart.text.square.fill", 0x1C7ED6),
            ("capsule.fill", 0xF06595), ("capsule.portrait.fill", 0xFF922B), ("pills.circle.fill", 0x20C997),
            ("cross.vial.fill", 0x20C997), ("syringe.fill", 0x15AABF), ("bandage.fill", 0xF76707),
            ("medical.thermometer.fill", 0xFF922B), ("thermometer.medium", 0xE64980), ("stethoscope", 0x12B886),
            ("facemask.fill", 0x845EF7), ("waveform.path.ecg", 0x7950F2), ("heart.circle.fill", 0xA47148),
            ("staroflife.fill", 0x339AF0), ("cross.fill", 0xFD7E14), ("cross.circle.fill", 0x5C7CFA),
            ("allergens", 0xF06595), ("ivfluid.bag.fill", 0x40C057), ("lungs.fill", 0x4C6EF5),
            ("brain.head.profile", 0x51CF66), ("eye.fill", 0x1C7ED6), ("ear.fill", 0xFF6B6B),
            ("mouth.fill", 0xFAB005), ("nose.fill", 0xCC5DE8), ("testtube.2", 0x20C997),
            ("drop.degreesign.fill", 0x15AABF), ("bolt.heart.fill", 0xF76707), ("figure.mind.and.body", 0xFF922B),
            ("list.bullet.clipboard.fill", 0xE64980), ("alarm.fill", 0x12B886), ("timer", 0x845EF7),
            ("calendar.badge.clock", 0x7950F2), ("hand.raised.fill", 0xA47148), ("scalemass.fill", 0x339AF0),
            ("figure.walk.motion", 0xFD7E14), ("heart.fill", 0xFF4D6D),
        ])),
        PhotoQuickIconGroup(korean: "육아·가족", english: "Baby & family", icons: icons([
            ("stroller.fill", 0xFF6B9A), ("figure.2.and.child.holdinghands", 0xE64980), ("birthday.cake.fill", 0xFF9F1C),
            ("figure.and.child.holdinghands", 0x845EF7), ("teddybear.fill", 0x7950F2), ("face.smiling.inverse", 0xA47148),
            ("hands.sparkles.fill", 0x339AF0), ("moon.stars.fill", 0xFD7E14), ("balloon.fill", 0x5C7CFA),
            ("balloon.2.fill", 0xF06595), ("gift.fill", 0x40C057), ("person.2.fill", 0x4C6EF5),
            ("person.3.fill", 0x51CF66), ("figure.wave", 0x1C7ED6), ("hands.clap.fill", 0xFF6B6B),
            ("hand.wave.fill", 0xFAB005), ("puzzlepiece.fill", 0xCC5DE8), ("party.popper.fill", 0x20C997),
            ("crown.fill", 0x15AABF), ("music.note.house.fill", 0xF76707), ("heart.fill", 0xFF4D6D),
            ("house.fill", 0xE8590C), ("drop.fill", 0x339AF0), ("bed.double.fill", 0x7048E8),
            ("shower.fill", 0x7950F2), ("tshirt.fill", 0xA47148), ("book.fill", 0x5C7CFA),
            ("figure.walk", 0xFD7E14), ("sun.max.fill", 0xFCC419), ("star.fill", 0xFAB005),
        ])),
        PhotoQuickIconGroup(korean: "먹기·마시기", english: "Food & drink", icons: icons([
            ("drop.fill", 0x339AF0), ("fork.knife", 0xFD7E14), ("cup.and.saucer.fill", 0xA47148),
            ("mug.fill", 0x51CF66), ("wineglass.fill", 0x1C7ED6), ("takeoutbag.and.cup.and.straw.fill", 0xFF6B6B),
            ("carrot.fill", 0xFAB005), ("fish.fill", 0xCC5DE8), ("birthday.cake.fill", 0xFF9F1C),
            ("popcorn.fill", 0x15AABF), ("fork.knife.circle.fill", 0xF76707), ("frying.pan.fill", 0xFF922B),
            ("refrigerator.fill", 0xE64980), ("oven.fill", 0x12B886), ("cooktop.fill", 0x845EF7),
            ("microwave.fill", 0x7950F2), ("drop.circle.fill", 0xA47148), ("flame.fill", 0xFF6B00),
            ("basket.fill", 0xFD7E14), ("bag.fill", 0x5C7CFA), ("cart.fill", 0xF06595),
            ("leaf.fill", 0x51CF66), ("takeoutbag.and.cup.and.straw", 0x4C6EF5), ("cup.and.saucer", 0x51CF66),
            ("wineglass", 0x1C7ED6), ("birthday.cake", 0xFF6B6B),
        ])),
        PhotoQuickIconGroup(korean: "운동", english: "Exercise", icons: icons([
            ("figure.walk", 0x15AABF), ("figure.run", 0xF76707), ("dumbbell.fill", 0x495057),
            ("figure.hiking", 0xE64980), ("figure.yoga", 0x12B886), ("figure.pool.swim", 0x845EF7),
            ("bicycle", 0x7950F2), ("figure.outdoor.cycle", 0xA47148), ("figure.strengthtraining.traditional", 0x339AF0),
            ("figure.strengthtraining.functional", 0xFD7E14), ("figure.dance", 0x5C7CFA), ("figure.boxing", 0xF06595),
            ("figure.climbing", 0x40C057), ("figure.jumprope", 0x4C6EF5), ("figure.skiing.downhill", 0x51CF66),
            ("figure.snowboarding", 0x1C7ED6), ("figure.soccer", 0xFF6B6B), ("figure.basketball", 0xFAB005),
            ("figure.tennis", 0xCC5DE8), ("figure.golf", 0x20C997), ("figure.badminton", 0x15AABF),
            ("figure.table.tennis", 0xF76707), ("figure.baseball", 0xFF922B), ("figure.volleyball", 0xE64980),
            ("figure.martial.arts", 0x12B886), ("figure.pilates", 0x845EF7), ("figure.rower", 0x7950F2),
            ("figure.stair.stepper", 0xA47148), ("figure.elliptical", 0x339AF0), ("figure.cooldown", 0xFD7E14),
            ("figure.core.training", 0x5C7CFA), ("figure.flexibility", 0xF06595), ("figure.mixed.cardio", 0x40C057),
            ("figure.step.training", 0x4C6EF5), ("sportscourt.fill", 0x51CF66), ("soccerball", 0x1C7ED6),
            ("basketball.fill", 0xFF6B6B), ("tennis.racket", 0xFAB005), ("football.fill", 0xCC5DE8),
            ("baseball.fill", 0x20C997), ("volleyball.fill", 0x15AABF), ("trophy.fill", 0xF76707),
            ("medal.fill", 0xFF922B), ("stopwatch.fill", 0xE64980), ("figure.roll", 0x12B886),
            ("figure.archery", 0x845EF7), ("figure.bowling", 0x7950F2), ("figure.surfing", 0xA47148),
        ])),
        PhotoQuickIconGroup(korean: "수면·휴식", english: "Sleep & rest", icons: icons([
            ("bed.double.fill", 0x7048E8), ("moon.zzz.fill", 0x4263EB), ("alarm.fill", 0xF06595),
            ("moon.fill", 0x40C057), ("moon.stars.fill", 0x4C6EF5), ("sunrise.fill", 0x51CF66),
            ("sunset.fill", 0x1C7ED6), ("powersleep", 0xFF6B6B), ("zzz", 0xFAB005),
            ("sofa.fill", 0xCC5DE8), ("chair.lounge.fill", 0x20C997), ("bathtub.fill", 0x15AABF),
            ("lamp.desk.fill", 0xF76707), ("lamp.floor.fill", 0xFF922B), ("lightbulb.fill", 0xE64980),
            ("bell.fill", 0x12B886), ("headphones", 0x845EF7), ("figure.mind.and.body", 0x7950F2),
            ("wind", 0xA47148), ("cloud.moon.fill", 0x339AF0), ("sparkles", 0xFD7E14),
            ("leaf.fill", 0x51CF66), ("cup.and.saucer.fill", 0xA47148), ("book.fill", 0x5C7CFA),
            ("music.note", 0x4C6EF5), ("tv.fill", 0x51CF66),
        ])),
        PhotoQuickIconGroup(korean: "생활·집안일", english: "Home & errands", icons: icons([
            ("house.fill", 0xE8590C), ("washer.fill", 0x20C997), ("cart.fill", 0x15AABF),
            ("shower.fill", 0xF76707), ("bathtub.fill", 0xFF922B), ("trash.fill", 0xE64980),
            ("dryer.fill", 0x12B886), ("dishwasher.fill", 0x845EF7), ("sink.fill", 0x7950F2),
            ("toilet.fill", 0xA47148), ("spigot.fill", 0x339AF0), ("bubbles.and.sparkles.fill", 0xFD7E14),
            ("tshirt.fill", 0x5C7CFA), ("bag.fill", 0xF06595), ("creditcard.fill", 0x40C057),
            ("wonsign.circle.fill", 0x4C6EF5), ("dollarsign.circle.fill", 0x51CF66), ("car.fill", 0x1C7ED6),
            ("bus.fill", 0xFF6B6B), ("tram.fill", 0xFAB005), ("airplane", 0xCC5DE8),
            ("fuelpump.fill", 0x20C997), ("key.fill", 0x15AABF), ("lock.fill", 0xF76707),
            ("envelope.fill", 0xFF922B), ("phone.fill", 0xE64980), ("scissors", 0x12B886),
            ("hammer.fill", 0x845EF7), ("wrench.and.screwdriver.fill", 0x7950F2), ("shippingbox.fill", 0xA47148),
            ("umbrella.fill", 0x339AF0), ("sun.max.fill", 0xFCC419), ("cloud.rain.fill", 0x5C7CFA),
            ("snowflake", 0xF06595), ("door.left.hand.closed", 0x40C057), ("lightbulb.fill", 0x4C6EF5),
            ("bed.double.fill", 0x7048E8), ("refrigerator.fill", 0x1C7ED6), ("trash.circle.fill", 0xFF6B6B),
        ])),
        PhotoQuickIconGroup(korean: "반려동물·자연", english: "Pets & nature", icons: icons([
            ("pawprint.fill", 0xA47148), ("leaf.fill", 0x51CF66), ("tree.fill", 0x2B8A3E),
            ("hare.fill", 0x5C7CFA), ("tortoise.fill", 0xF06595), ("bird.fill", 0x40C057),
            ("fish.fill", 0x4C6EF5), ("ladybug.fill", 0x51CF66), ("ant.fill", 0x1C7ED6),
            ("lizard.fill", 0xFF6B6B), ("camera.macro", 0xFAB005), ("laurel.leading", 0xCC5DE8),
            ("globe.americas.fill", 0x20C997), ("mountain.2.fill", 0x15AABF), ("sun.max.fill", 0xFCC419),
            ("cloud.sun.fill", 0xFF922B), ("drop.fill", 0x339AF0), ("flame.fill", 0xFF6B00),
            ("snowflake", 0x845EF7), ("wind", 0x7950F2), ("tornado", 0xA47148),
            ("leaf.circle.fill", 0x339AF0), ("carrot.fill", 0xFD7E14), ("pawprint.circle.fill", 0x5C7CFA),
            ("sparkles", 0xF06595),
        ])),
        PhotoQuickIconGroup(korean: "공부·일", english: "Study & work", icons: icons([
            ("book.fill", 0x5C7CFA), ("pencil", 0xFAB005), ("laptopcomputer", 0xCC5DE8),
            ("graduationcap.fill", 0x20C997), ("briefcase.fill", 0x15AABF), ("books.vertical.fill", 0xF76707),
            ("book.closed.fill", 0xFF922B), ("text.book.closed.fill", 0xE64980), ("newspaper.fill", 0x12B886),
            ("doc.text.fill", 0x845EF7), ("folder.fill", 0x7950F2), ("paperclip", 0xA47148),
            ("calendar", 0x339AF0), ("checklist", 0xFD7E14), ("list.bullet", 0x5C7CFA),
            ("square.and.pencil", 0xF06595), ("highlighter", 0x40C057), ("pencil.and.ruler.fill", 0x4C6EF5),
            ("ruler.fill", 0x51CF66), ("backpack.fill", 0x1C7ED6), ("studentdesk", 0xFF6B6B),
            ("desktopcomputer", 0xFAB005), ("keyboard.fill", 0xCC5DE8), ("printer.fill", 0x20C997),
            ("chart.bar.fill", 0x15AABF), ("chart.pie.fill", 0xF76707), ("brain", 0xFF922B),
            ("lightbulb.fill", 0xE64980), ("character.book.closed.fill", 0x12B886), ("abc", 0x845EF7),
            ("function", 0x7950F2), ("globe", 0xA47148), ("signature", 0x339AF0),
            ("mic.fill", 0xFD7E14), ("video.fill", 0x5C7CFA), ("phone.fill", 0xF06595),
            ("envelope.fill", 0x40C057), ("clock.fill", 0x4C6EF5), ("person.crop.square.fill", 0x51CF66),
            ("bubble.left.and.bubble.right.fill", 0x1C7ED6),
        ])),
        PhotoQuickIconGroup(korean: "취미·여가", english: "Hobbies & fun", icons: icons([
            ("music.note", 0x845EF7), ("gamecontroller.fill", 0x7950F2), ("paintbrush.fill", 0xA47148),
            ("camera.fill", 0x339AF0), ("guitars.fill", 0xFD7E14), ("pianokeys", 0x5C7CFA),
            ("headphones", 0xF06595), ("film.fill", 0x40C057), ("tv.fill", 0x4C6EF5),
            ("theatermasks.fill", 0x51CF66), ("paintpalette.fill", 0x1C7ED6), ("photo.fill", 0xFF6B6B),
            ("puzzlepiece.fill", 0xFAB005), ("dice.fill", 0xCC5DE8), ("suit.heart.fill", 0x20C997),
            ("airplane", 0x15AABF), ("map.fill", 0xF76707), ("binoculars.fill", 0xFF922B),
            ("tent.fill", 0xE64980), ("beach.umbrella.fill", 0x12B886), ("sailboat.fill", 0x845EF7),
            ("figure.fishing", 0x7950F2), ("popcorn.fill", 0xA47148), ("ticket.fill", 0x339AF0),
            ("music.mic", 0xFD7E14), ("book.fill", 0x5C7CFA), ("scissors", 0xF06595),
            ("camera.aperture", 0x40C057), ("gamecontroller", 0x4C6EF5), ("teddybear.fill", 0x51CF66),
            ("party.popper.fill", 0x1C7ED6), ("balloon.fill", 0xFF6B6B),
        ])),
        PhotoQuickIconGroup(korean: "기분·습관", english: "Mood & habits", icons: icons([
            ("star.fill", 0xFAB005), ("checkmark.seal.fill", 0x1C7ED6), ("sparkles", 0xFF6B6B),
            ("flame.fill", 0xFF6B00), ("bolt.fill", 0xCC5DE8), ("gift.fill", 0x20C997),
            ("hand.thumbsup.fill", 0x15AABF), ("face.smiling", 0xF76707), ("crown.fill", 0xFF922B),
            ("trophy.fill", 0xE64980), ("target", 0x12B886), ("flag.fill", 0x845EF7),
            ("bell.fill", 0x7950F2), ("clock.fill", 0xA47148), ("hourglass", 0x339AF0),
            ("smoke.fill", 0xFD7E14), ("nosign", 0x5C7CFA), ("xmark.circle.fill", 0xF06595),
            ("exclamationmark.circle.fill", 0x40C057), ("lightbulb.fill", 0x4C6EF5), ("cloud.sun.fill", 0x51CF66),
            ("heart.fill", 0xFF4D6D), ("heart.slash.fill", 0xFF6B6B), ("hand.thumbsdown.fill", 0xFAB005),
            ("checkmark.circle.fill", 0xCC5DE8), ("repeat", 0x20C997), ("arrow.counterclockwise.circle.fill", 0x15AABF),
            ("medal.fill", 0xF76707), ("sun.max.fill", 0xFCC419), ("moon.fill", 0xE64980),
            ("cloud.bolt.rain.fill", 0x12B886), ("face.dashed.fill", 0x845EF7), ("eyes", 0x7950F2),
        ])),
    ]

    public static let all: [PhotoQuickIcon] = groups.flatMap(\.icons)

    /// What the picker shows before More: one icon standing for each category,
    /// plus two everyday extras, twelve in all.
    public static let featured: [PhotoQuickIcon] = [
        "pills.fill", "stroller.fill", "drop.fill", "fork.knife", "figure.walk", "dumbbell.fill",
        "bed.double.fill", "house.fill", "pawprint.fill", "book.fill", "music.note", "star.fill",
    ].compactMap { symbol in all.first { $0.symbol == symbol } }

    private static let colors: [String: UInt32] = Dictionary(
        all.map { ($0.symbol, $0.rgb) }, uniquingKeysWith: { first, _ in first }
    )

    /// Colour for a symbol from the catalogue; nil for anything else.
    public static func rgb(for symbol: String) -> UInt32? { colors[symbol] }
}

#if canImport(SwiftUI)
public extension Color {
    init(photoQuickRGB rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }

    /// The icon's colour, or nil when the symbol is not in the catalogue.
    static func photoQuickIcon(_ symbol: String) -> Color? {
        PhotoQuickIcons.rgb(for: symbol).map { Color(photoQuickRGB: $0) }
    }
}
#endif
