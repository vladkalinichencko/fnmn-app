# Поставка статьи одним tar

## Задача

Mac передаёт статью и вложения в одном несжатом tar. Первым идёт `package.json`, за ним файлы по относительным путям. Приложение читает текст и метаданные до распаковки изображений.

## Использование

Приложение, подготовка по ссылке:

```swift
let archive = try await mac.port.delivery(of: job.id, connection: connection)   // tar во временной папке
try await library.store(archive: archive)
```

Приложение, папка REED и выбранный файл:

```swift
for url in deliveries where url.pathExtension == "tar" {
    next = try storeArticle(archive: url, into: next)
}
```

Mac, адаптер и задание:

```python
delivery = import_link(url, folders, LIVE, report)      # Delivery(package: dict, files: dict[str, bytes])
write_delivery(job_folder / "delivery.tar", delivery)
```

Mac, перегон уже готовых поставок:

```python
delivery = read_delivery(path)
package["folders"] = row["folders"]
write_delivery(path.with_suffix(".tar"), Delivery(package, files))
```

## Форма

REEDCore:

```swift
/// One prepared material as the Mac delivers it: an uncompressed USTAR archive whose first entry is
/// `package.json` and whose other entries are the files its Markdown names, by their relative paths.
/// It is read in one pass with a fixed buffer, so a delivery never sits in memory whole.
public struct DeliveryArchive {
    public init(url: URL)
    /// Reads the package, then copies every other entry to the file `destination` names for its path.
    public func unpack(filesInto destination: (String) throws -> URL) throws -> ImportPackage  // not implemented
}

extension LibraryFile {
    /// A new revision gets `text.json` and the archive's files; the package enters the catalog.
    public func storeArticle(archive: URL, into snapshot: LibrarySnapshot) throws -> LibrarySnapshot  // not implemented
}
```

`storeArticle(_ package:files:into:)` с `[String: Data]` уходит: у картинок один путь в библиотеку, через архив. `storeBrowserLibrary` читает `deliveries/*.tar`, `storePicked` принимает `.tar` и `.json`. `MacServicePort.package(of:)` становится `delivery(of:) -> URL` поверх `URLSession.download`, ответ пишется на диск, а не в `Data`.

Mac:

```python
@dataclass
class Delivery:
    package: dict               # ImportPackage без files
    files: dict[str, bytes]

def package(url, content, folders) -> Delivery
def write_delivery(path: Path, delivery: Delivery) -> None   # USTAR, package.json первым, запись через .incoming
def read_delivery(path: Path) -> Delivery                    # tar; старый .json с base64 понимает только он
```

`GET /jobs/{id}/package` возвращает архив с типом `application/x-tar`. В общей папке архивы лежат в `deliveries/`.

Архив знает только `DeliveryArchive` на одной стороне и `write_delivery`/`read_delivery` на другой. Каталог библиотеки видит `ImportPackage` и пути файлов; как они уложены в поставке, он не знает. Пути проверяет `LibraryFile.articleFile`, как сейчас: запись за пределы папки статьи — ошибка.

## Решение

Формат выбран из двух: папка на поставку с отдельными файлами и один tar. Tar взят потому, что и iCloud, и сеть получают один файл на материал, а обе стороны читают и пишут его потоком. Абстракция источника в приложении — это сам архив на диске: у него один формат и один читатель, поэтому протокол источника с одной реализацией не заводится.

## Принятые компромиссы

- Принимаем свой разбор USTAR в REEDCore (заголовок 512 байт, размер в восьмеричной записи, выравнивание данных до 512) в обмен на отсутствие зависимости: в iOS нет открытого API для tar.
- Принимаем ограничение USTAR на длину пути (имя до 100 символов, вместе с префиксом до 255) в обмен на то, что читатель не разбирает заголовки PAX. Mac пишет `format=tarfile.USTAR_FORMAT` и падает на слишком длинном пути, а не пишет PAX молча.
- Принимаем разовый перегон 1,8 ГБ на Mac в обмен на один путь чтения в приложении.

## Альтернативы

- Папка на поставку (`package.json` и файлы рядом): в iCloud несколько тысяч файлов вместо 1471, по сети запрос на каждую картинку.
- Протокол `ArticleSource` с адаптерами для Mac и папки: при одном формате на диске второй реализации нет, протокол только добавил бы слой.

## Жизнь файла задания

Mac держит `delivery.tar` (и скачанный `mp4`) во временной папке, пока телефон не подтвердит, что сохранил его: после успешного `library.store(archive:)` или `storeVideoFile` приложение шлёт `DELETE /jobs/{id}`, и сервис удаляет файл и забывает задание. Отправка сама по себе файл не удаляет: оборванная загрузка повторяется с того же задания.

## Первый шаг

`DeliveryArchive` с тестом на архив из `tarfile` (package.json, вложенный путь, пустой файл, файл ровно в 512 байт) и `write_delivery`/`read_delivery` с тестом круга на Mac.
