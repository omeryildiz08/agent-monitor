# Agent Monitor

Agent Monitor, Mac’indeki Claude Code ve Codex oturumlarını menü çubuğunda tek listede toplar.

- Hangi sohbetin çalıştığını, bittiğini, takıldığını veya senden karar beklediğini gösterir ve bildirir.
- Claude ve Codex hesap kotanı gösterir. %20 ve %5 kaldığında uyarır.
- Claude’un değişikliklerini tek tıkla salt okunur bir Claude subagent’ına veya Codex’e inceletir. Bulguları asıl sohbete geri taşır.

Her şey Mac’inde çalışır. Agent Monitor’ün kendi sunucusu yoktur. Kota ve inceleme istekleri, Mac’inde kurulu Claude Code ve Codex üzerinden senin hesabınla yapılır.

## Kurulum

Hazır bir indirme dosyası yoktur. Uygulamayı kendi Mac’inde derlersin.

### Gerekenler

| Gereken | Not |
| --- | --- |
| Apple Silicon Mac, macOS 14 veya üzeri | `uname -m` çıktısı `arm64` olmalı. |
| Xcode 16.3 veya üzeri | App Store’dan kur ve bir kez aç. Yalnızca Command Line Tools yetmez. |
| Claude Code, Codex veya ikisi | Oturumun açık olmalı. Sohbetleri uygulamadan açmak için VS Code uzantıları gerekir. |
| Yaklaşık 1 GB boş alan | Derleme dosyaları için. |

### Agent’ına kurdur

Aşağıdaki metni Claude Code veya Codex’e yapıştır.

```text
https://github.com/omeryildiz08/agent-monitor deposundaki Agent Monitor’ü bu Mac’e kur.
README.md dosyasındaki "Gerekenler" ve "Elle kur" bölümlerini izle.

- Önce gerekenleri denetle. Eksik varsa dur ve bana ne kurmam gerektiğini söyle.
- sudo gerektiren bir komutu bana sormadan çalıştırma.
- ~/.claude/settings.json ve ~/.codex/hooks.json dosyalarını elle değiştirme. Bağlantıyı uygulamanın düğmeleri kurar.
- Uygulamayı açtıktan sonra dur ve bana README’deki "İlk açılış" adımlarını sırayla anlat. O adımları ben yapacağım.
```

### Elle kur

1. Gerekenleri denetle. İlk komut `arm64`, ikincisi Xcode 16.3 veya üzerini göstermeli.

   ```sh
   uname -m
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -version
   ```

2. Depoyu indir.

   ```sh
   git clone https://github.com/omeryildiz08/agent-monitor.git
   cd agent-monitor
   ```

3. Derle. İlk derleme GRDB bağımlılığını indirir ve birkaç dakika sürebilir.

   ```sh
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./scripts/build-app.sh
   ```

4. Uygulamalar klasörüne kopyala ve aç.

   ```sh
   ditto 'dist/Agent Monitor.app' '/Applications/Agent Monitor.app'
   open '/Applications/Agent Monitor.app'
   ```

Uygulamayı bağlantı kurmadan önce kalıcı yerine kopyala. Claude Code ve Codex, uygulamanın içindeki yardımcı programı tam yoluyla çağırır.

### İlk açılış

Agent Monitor’ün Dock simgesi yoktur. Menü çubuğundaki robot simgesine tıkla.

1. **Bildirimleri etkinleştir** düğmesine bas ve macOS iznini ver.
2. Claude Code satırında **Bu Mac’e bağla** düğmesine bas.
3. Codex kullanıyorsan Codex satırında **Bu Mac’e bağla** düğmesine bas. Ardından [Codex’i bağla](#codexi-bağla) bölümündeki onayı ver.
4. Claude Code veya Codex’te yeni bir sohbet açıp mesaj gönder. Sohbet birkaç saniye içinde listede görünür.

### Güncelle

Menüdeki güç düğmesiyle uygulamayı kapat. Depo klasöründe şu komutları çalıştır.

```sh
git pull
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./scripts/build-app.sh
ditto 'dist/Agent Monitor.app' '/Applications/Agent Monitor.app'
open '/Applications/Agent Monitor.app'
```

Bir satırda **Bağlantıyı güncelle** görünürse bas. Codex için `/hooks` ekranında yeni komutları yeniden onayla.

### Kaldır

1. Claude Code ve Codex satırlarındaki menülerden **Bağlantıyı kaldır** seçeneğini kullan. Bu adımı atlarsan iki araç da silinmiş bir programı çağırmaya devam eder.
2. **Kota** sekmesinde, Claude Code altında **Durum satırını kaldır** görünüyorsa ona da bas.
3. Güç düğmesiyle uygulamayı kapat.
4. Uygulamalar klasöründen **Agent Monitor**’ü Çöp Sepeti’ne taşı.
5. Yerel kayıtları da silmek istersen `~/Library/Application Support/Agent Monitor` klasörünü Çöp Sepeti’ne taşı.

### Sorun giderme

| Belirti | Çözüm |
| --- | --- |
| `SwiftUIMacros` bulunamadı hatası | Derleme Command Line Tools ile çalışıyor. Komutu `DEVELOPER_DIR` ile birlikte, yukarıdaki gibi çalıştır. |
| Xcode lisans veya ilk kurulum hatası | Xcode’u bir kez aç, lisansı kabul et ve ek bileşenlerin kurulmasını bekle. |
| Robot simgesi görünmüyor | Menü çubuğunda yer kalmamış olabilir. Başka bir simgeyi kapatıp tekrar bak. |
| Claude sohbeti listede yok | Bağlantıdan önce açılmış olabilir. Yeni bir sohbet aç. |
| Codex sohbeti listede yok | `/hooks` onayı eksiktir. [Codex’i bağla](#codexi-bağla) bölümüne bak. |
| Bildirim gelmiyor | Sistem Ayarları’nda Bildirimler altından Agent Monitor’e izin ver. |
| Claude kotası okunamıyor | Claude Code’u güncelle ve hesabına giriş yaptığını kontrol et. |

## Claude Code bağlantısı

Bağlantı, Claude Code’un kullanıcı ayarındaki `~/.claude/settings.json` dosyasına Agent Monitor hook’larını ekler. Uygulama mutlak bir `CLAUDE_CONFIG_DIR` ile açılmışsa o dizindeki ayarı kullanır. **Bağlantıyı kaldır** yalnızca Agent Monitor’ün hook’larını çıkarır. Taşınan uygulama için menüde **Bağlantıyı güncelle** seçeneğini kullan. [Claude Code ayar kapsamları](https://code.claude.com/docs/en/settings#compare-the-scope-of-each-settings-file)

Bağlantıyı kurduktan sonra Claude Code’da yeni bir oturum aç veya mevcut oturuma yeni bir mesaj gönder. Menü son gözlenen olayı gösterir. Claude beklenmedik biçimde kapanırsa son durum yeni bir olay gelene kadar kalabilir. macOS bildirim izni, menüdeki oturum listesini etkilemez.

### Codex’i bağla

1. **Oturumlar** sekmesinde Codex satırındaki **Bu Mac’e bağla** düğmesine bas.
2. Terminal’de Codex’i aç. `codex` komutu yoksa aşağıdaki komut VS Code uzantısındaki kopyayı açar.
3. `/hooks` ekranında Agent Monitor’ün komutlarını incele ve onayla.
4. VS Code veya Terminal’de yeni bir Codex sohbeti aç.
5. Herhangi bir kullanıcı isteği gönder.
6. Agent Monitor’de Codex oturumunu ve yanıt tamamlanınca gelen bildirimi kontrol et.

```sh
"$(ls -d ~/.vscode/extensions/openai.chatgpt-*/bin/macos-aarch64/codex | tail -1)"
```

Agent Monitor hook’ları `$CODEX_HOME/hooks.json` dosyasına ekler. `CODEX_HOME` tanımlıysa uygulamayı aynı değerle aç. Varsayılan yol `~/.codex/hooks.json` dosyasıdır. Daha önce açık olan Codex istemcisi ayarı yüklemezse istemciyi yeniden aç. Codex, değişen hook komutları için yeniden onay isteyebilir. [Codex hook kurulumu ve güven onayı](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks)

Normal Codex sohbetleri de **Çalışıyor**, **Yanıt hazır**, **Kesildi** ve **Oturum kapandı** durumlarını gönderir. Codex yanıtı tamamlandığında ilgili bildirimin eyleminden sohbeti VS Code’da açabilirsin.

## İnceleme

### Claude subagent’ına incelet

Claude yanıtı hazır olduğunda satırdaki veya bildirimdeki **Claude’a incelet** düğmesine bas. Commit edilmemiş değişiklik varsa onu, yoksa son commit’i inceler. Kapsamı kendin seçmek için **Review hazırla** penceresindeki **Claude subagent** hedefini kullan.

Agent Monitor, oturumu `--fork-session` ile kopyalar. Subagent önceki konuşmanın bağlamını taşır. Değişiklikleri Agent Monitor okur ve isteğe ekler. Subagent yalnızca okuma araçlarını kullanır ve asıl oturumu değiştirmez. İnceleme Claude kotanı kullanır. Bitene kadar Agent Monitor’ü açık tut.

Satır **Claude inceliyor**, **Review tamamlandı** veya **Review hatası** durumunu gösterir. Bitince bildirim gelir. **Review ayrıntıları** sonucu gösterir. Tamamlanmayan incelemeyi **Yeniden dene** ile tekrar başlatabilirsin.

Agent Monitor, VS Code’daki en yeni Claude Code uzantısının CLI dosyasını, yoksa yaygın kurulum yollarını kullanır. Başka kurulum için `--claude-cli /mutlak/yol/claude` ver.

#### Bulguları asıl oturuma gönder

Claude subagent veya yeni Codex sohbetindeki inceleme bitince **Review ayrıntıları** penceresinde **Bulguları oturuma gönder** düğmesine bas. Claude incelemesinde aynı eylem bildirimde de bulunur.

Agent Monitor bulguları bir düzeltme isteğine ekler, panoya kopyalar ve asıl Claude oturumunu VS Code’da açar. Önce projenin VS Code penceresini öne getir. Sohbet kapalıysa mesaj kutuya hazır yazılır. Sohbet zaten açıksa uzantı metni uygulamaz, ⌘V ile yapıştır. Mesajı her durumda sen gönderirsin. Terminal oturumlarında metni panodan yapıştır. [VS Code bağlantısı](https://code.claude.com/docs/en/vs-code-settings#launch-a-vs-code-tab-from-other-tools)

### Codex’e review gönder

**Review hazırla** penceresinde repo yolunu, branch’i ve inceleme kapsamını kontrol et. Bildirimdeki **Codex’e gönder** eylemi de bu pencereyi açar. [Apple bildirim eylemleri](https://developer.apple.com/documentation/usernotifications/handling-notifications-and-notification-related-actions)

#### Geçmiş sohbet

1. **Codex sohbeti** seçeneğini aç.
2. Codex geçmişinden aynı çalışma alanına ait sohbeti seç.
3. **Kuyruğa gönder** düğmesine bas.
4. Açılan VS Code sohbetinde review referansını bul.
5. Referansı gördüğünde **İsteği VS Code’da gördüm** düğmesine bas.
6. Codex çalışmaya başlayınca **Review’ın başladığını gördüm** düğmesine bas.

Sohbet listesi, aynı Git çalışma ağacının kökünde veya Claude oturumunun çalışma klasöründe kayıtlı sohbetleri gösterir. Daha geriye gitmek için **Daha eski sohbetler** düğmesini kullan. Kuyruk, seçilen sohbetin modelini ve izinlerini kullanır. [Codex sohbet listesi](https://learn.chatgpt.com/docs/app-server#list-threads-with-pagination--filters), [Codex CLI kuyruk komutu](https://learn.chatgpt.com/docs/developer-commands?surface=cli#codex-queue)

#### Yeni sohbet

1. **Yeni Codex** seçeneğini seç.
2. **Yeni sohbette incele** düğmesine bas.
3. İnceleme tamamlanana kadar Agent Monitor’ü açık tut.
4. **Sohbeti VS Code’da aç** düğmesine bas.

Agent Monitor, yeni sohbeti repo klasöründe salt okunur izinlerle oluşturur. İlk inceleme turunun başlangıcını ve sonucunu Codex App Server olaylarından kaydeder. [Codex App Server](https://learn.chatgpt.com/docs/app-server#start-or-resume-a-thread)

Agent Monitor, kurulu VS Code uzantılarındaki en yeni ARM64 Codex CLI dosyasını seçer. Başka kurulum için `--codex-cli /mutlak/yol/codex` ver. Ortak bir yerel App Server kullanıyorsan `--codex-socket /mutlak/yol.sock` ver.

## Durumlar ve yerel veri

- **Çalışıyor** Claude Code veya Codex bir kullanıcı isteği alınca görünür.
- **Yanıt hazır** ana oturumdaki bir yanıt turu tamamlanınca görünür.
- **Onay bekliyor** Claude Code veya Codex araç izni istediğinde görünür. Claude’un soruları, plan onayı ve MCP formları da bu durumu açar. Her istek için bir bildirim gelir. İzin verdiğin araç bitince durum **Çalışıyor** olur.
- **Hareket yok** uyarısı, çalışan bir oturumdan 20 dakika boyunca hiçbir olay gelmezse satırda görünür ve bir bildirim gönderilir. Biten her araç hareket sayılır. Agent kapanmış, takılmış veya tek bir uzun komut çalıştırıyor olabilir.
- **Kesildi**, **Hata** ve **Oturum kapandı** ilgili hook olaylarıyla görünür.
- **Kuyruğa alındı** Codex CLI seçilen sohbet için bir kuyruk kaydı döndürünce görünür.
- **VS Code’da görüldü** ve **Review başladı** mevcut sohbetlerde kullanıcının ayrı doğrulamalarını kaydeder.
- **Review tamamlandı** yeni sohbetin inceleme turu tamamlandığında görünür.
- **Teslimat belirsiz** kuyruk onayı doğrulanamadığında görünür. Codex sohbetini kontrol et.

Satırda sohbetin başlığı, başlık yoksa Git branch’i görünür. Agent Monitor başlığı Claude ve Codex’in kendi yerel kayıtlarından okur, veritabanına yazmaz. Bildirimlerde de bu başlık yer alır.

Satırdaki çarpı düğmesi oturumu listeden kaldırır. **Kapananları kaldır** kapanan oturumların tümünü kaldırır. Sohbetler silinmez. Kaldırılan oturum yeni bir mesaj veya onay isteğiyle geri gelir.

Eski sürümden geçerken onay bildirimleri için iki sağlayıcıda da **Bağlantıyı güncelle** düğmesine bas. Ardından Codex’te `/hooks` ekranından yeni komutları onayla.

Varsayılan veritabanı `~/Library/Application Support/Agent Monitor/monitor.sqlite` yolundadır. Hook’lar oturum kimliğini, çalışma klasörünü, istemciyi, olay türünü, onay bekleyen aracın adını ve zamanı işler. Araç komutu kaydedilmez. Yanıt metni ve kullanıcı isteği veritabanına yazılmaz. Claude Stop tekrarlarını yanıt parmak izi ve varsa kullanıcı turu kimliği ayırır. Codex Stop tekrarlarını oturum ve tur kimliğiyle birleştirir. Oturum kimliği, aynı çalışma klasöründeki oturumları birbirinden ayırır. [Claude Code olayları](https://code.claude.com/docs/en/hooks#hook-lifecycle)

Gönderim kaydı, Codex CLI çağrısından önce atomik olarak ayrılır. Onaylanan review metni yerel CLI üzerinden mevcut Codex oturumuna gider.

## Hesap kotası

Robot simgesinden Agent Monitor’ü aç. **Kota** sekmesinde bir sağlayıcı seç. Kart, sağlayıcının döndürdüğü pencereyi, kalan yüzdeyi ve varsa sıfırlanma zamanını gösterir. Pencerenin süresi dolarsa kart yeni ölçümü bekler.

- **Codex** ana hesap kotasını yerel App Server’dan okur. Ekran açıkken üç dakikada bir yeniler. **Kotayı yenile** düğmesi hemen sorgular. [Codex App Server kota çağrısı](https://learn.chatgpt.com/docs/app-server#6-rate-limits-chatgpt)
- **Claude Code** 5 saatlik ve haftalık kotayı yerel Claude Code CLI’dan okur. VS Code veya Terminal oturumu gerekmez ve model çağrısı yapılmaz. Ekran açıkken üç dakikada bir yenilenir. Bu CLI isteği deneyseldir, bir Claude Code güncellemesiyle değişebilir. İstek çalışmazsa önceden kurulmuş durum satırının son ölçümü görünür. [Claude Code durum satırı](https://code.claude.com/docs/en/statusline#rate-limit-usage)
- **Gemini** için CLI’daki `/stats model` yolunu ve Gemini API’nin AI Studio limit ekranını gösterir. [Gemini CLI kota bilgisi](https://geminicli.com/docs/get-started/#check-usage-and-quota), [Gemini API limitleri](https://ai.google.dev/gemini-api/docs/rate-limits)

Agent Monitor açıkken Claude ve Codex kotalarını beş dakikada bir denetler. Bir pencerede kalan kota %20’ye ve %5’e indiğinde birer bildirim gönderir. Uyarılar pencere sıfırlanınca yeniden çalışır.

Kota yüzdeleri, hesap veya model kotası pencerelerine aittir. Program, oturum token sayısından hesap kotası türetmez.

## Yol haritası

- Aynı yanıta hem Claude hem Codex incelemesi
- Cevaplanmayan onay istekleri için tekrar hatırlatma
- Gemini CLI oturumları. Gemini CLI bunun için [oturum hook’ları](https://geminicli.com/docs/hooks/) sağlar.
- Proje bazında açılan, salt okunur otomatik inceleme

## Geliştirme

### Geçici Git reposunda canlı doğrula

```sh
smoke="$(./scripts/prepare-smoke.sh)"
'/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code' -n "$smoke/AgentMonitor-Test"
```

1. VS Code sorarsa bu geçici çalışma alanını güvenilir olarak işaretle.
2. **Claude Code** panelinde yeni bir oturum aç.
3. Claude’a `Sample.swift dosyasını değiştirmeden tek cümleyle açıkla.` yaz.
4. Agent Monitor’de **AgentMonitor-Test** satırını bul.
5. Satırda önce **Çalışıyor**, sonra **Yanıt hazır** durumunu kontrol et.
6. Bildirimde **Oturumu aç** eylemini dene.

Eşzamanlı oturumları denemek için betiği ikinci kez çalıştır. Bir çalışma alanında iki Claude oturumu aç. Diğer çalışma alanında üçüncü oturumu aç. Her satırdaki kısa kimlik ve durum ayrı güncellenir. Repo adı aynıysa satırın üzerinde çalışma klasörü yolunu görebilirsin.

### Yerel test

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

Testler geçici kullanıcı ayarları ve Git repoları kullanır. Hook ekleme ve kaldırma işlemleri, eşzamanlı oturumlar, olay tekrarı ve review geçişleri doğrulanır.

Örnek bir Stop olayını ayrı bir veritabanına göndermek için aşağıdaki komutları çalıştır.

```sh
smoke="$(./scripts/prepare-smoke.sh)"
helper="$PWD/dist/Agent Monitor.app/Contents/Helpers/agent-monitor-hook"
CLAUDE_CODE_ENTRYPOINT=claude-vscode "$helper" --data-dir "$smoke/data" < "$smoke/stop.json"
open -n 'dist/Agent Monitor.app' --args --data-dir "$smoke/data"
```

## Lisans

[MIT](LICENSE)
