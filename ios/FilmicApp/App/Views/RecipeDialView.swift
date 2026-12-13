import FilmicEngine
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// Horizontal scrollable darkroom film stock dial with category pills, film canister accents,
/// 44pt comfortable hit targets, and selection haptics.
struct RecipeDialView: View {
    let categories: [String]
    @Binding var selectedCategory: String
    let recipes: [FilmRecipe]
    @Binding var selectedRecipe: FilmRecipe?

    private let amber = Color(red: 0.94, green: 0.78, blue: 0.56)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Category filter pills (calm cohesive amber tint)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories, id: \.self) { cat in
                        let active = (cat == selectedCategory)
                        Button {
                            tick()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedCategory = cat
                            }
                        } label: {
                            Text(shortCategoryTitle(cat))
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(active ? amber : Color.white.opacity(0.62))
                                .padding(.horizontal, 11)
                                .frame(minHeight: 32)
                                .background(
                                    active ? amber.opacity(0.16) : Color.white.opacity(0.06),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(active ? amber.opacity(0.45) : Color.clear, lineWidth: 0.8)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }

            // Film Stock Strip
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 9) {
                        ForEach(recipes) { recipe in
                            let isSelected = (recipe.id == selectedRecipe?.id)
                            let accent = Color(hex: recipe.accentHex)

                            Button {
                                tick()
                                selectedRecipe = recipe
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(accent)
                                            .frame(width: 8, height: 8)
                                        Text(recipeTypeBadge(recipe))
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.48))
                                        Spacer(minLength: 4)
                                    }

                                    Text(recipe.short)
                                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : .white.opacity(0.78))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(minWidth: 108, minHeight: 54, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isSelected ? accent.opacity(0.18) : Color.white.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(isSelected ? accent : Color.white.opacity(0.08), lineWidth: isSelected ? 1.4 : 0.8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .id(recipe.id)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .onChange(of: selectedRecipe?.id) { _, newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }

            // Active Recipe Tagline
            if let recipe = selectedRecipe {
                Text(recipe.tagline)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
                    .padding(.horizontal, 14)
            }
        }
    }

    private func tick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    private func shortCategoryTitle(_ raw: String) -> String {
        switch raw {
        case "Subtle / Portrait": return "Portrait"
        case "Warm / Everyday": return "Everyday"
        case "Vivid / Travel": return "Travel"
        case "Vivid / Slide": return "Slide"
        case "Cinema / Optical": return "Cinema"
        case "Monochrome": return "B&W"
        case "Digital / CCD": return "CCD"
        default: return raw
        }
    }

    private func recipeTypeBadge(_ recipe: FilmRecipe) -> String {
        if recipe.category == "Digital / CCD" { return "CCD" }
        if recipe.isBW { return "B&W" }
        return recipe.scanFilm ? "SLIDE" : "NEG"
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
