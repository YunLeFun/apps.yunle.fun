import SwiftUI
import WidgetKit

private struct SearchEntry: TimelineEntry {
    let date = Date()
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> SearchEntry { SearchEntry() }
    func getSnapshot(in context: Context, completion: @escaping (SearchEntry) -> Void) { completion(SearchEntry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SearchEntry>) -> Void) {
        completion(Timeline(entries: [SearchEntry()], policy: .never))
    }
}

@main
struct SearchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "YunleSearch", provider: Provider()) { _ in
            if #available(iOS 17, *) {
                content.containerBackground(.fill.tertiary, for: .widget)
            } else {
                content.padding()
            }
        }
        .configurationDisplayName("云乐坊搜索")
        .description("查找云应用、游戏和开发者。")
        .supportedFamilies([.systemSmall])
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "cloud.fill").font(.largeTitle).foregroundStyle(.blue)
            Text("云乐坊").font(.headline)
            Label("搜索", systemImage: "magnifyingglass").font(.body)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "yunlefun://search"))
    }
}
