import SwiftUI

/// Псевдоним обёртки `SwiftUI.State`.
///
/// В некоторых версиях macOS SDK имя `State` объявлено ещё и как макрос из модуля
/// `SwiftUIMacros`. Если плагина этого модуля нет в наборе инструментов
/// (встречается с Command Line Tools), атрибут `@State` не компилируется:
/// «plugin for module 'SwiftUIMacros' not found».
/// Атрибут через псевдоним типа всегда разрешается в property wrapper, а не в макрос,
/// поэтому плагин не нужен. Поведение идентично `@State`: SwiftUI распознаёт
/// хранилище по типу (`DynamicProperty`), а не по имени атрибута.
typealias ViewState<Value> = SwiftUI.State<Value>
