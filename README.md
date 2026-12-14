# Agent Monitor

Agent Monitor, Apple Silicon Mac’te yerel agent oturumlarını tek menüde toplar. Oturumları agent sağlayıcısı ve oturum kimliğiyle ayırır. Çalışma klasörünü ve varsa Git reposunu bağlam olarak gösterir.

Bu sürüm, Claude Code’un VS Code ve Terminal oturumlarını izler. Kullanıcı onayından sonra açık bir Codex sohbetine yerel CLI ile review isteği bırakır.

## Derle ve bağla

Xcode 16.3 veya üzeri, Swift 6.1 veya üzeri ve macOS 14 veya üzeri gerekir. İlk derleme sabitlenmiş GRDB bağımlılığını indirir.

Eski sürüm açıksa menüdeki güç düğmesiyle kapat.

```sh
./scripts/build-app.sh
open 'dist/Agent Monitor.app'
```

1. Claude Code satırında **Bu Mac’e bağla** düğmesine bas.
2. Banner istiyorsan **Bildirimleri etkinleştir** düğmesine bas.

Bağlantı, Claude Code’un kullanıcı ayarındaki `~/.claude/settings.json` dosyasına Agent Monitor hook’larını ekler. Uygulama mutlak bir `CLAUDE_CONFIG_DIR` ile açılmışsa o dizindeki ayarı kullanır. **Bağlantıyı kaldır** yalnızca Agent Monitor’ün hook’larını çıkarır. Taşınan uygulama için menüde **Bağlantıyı güncelle** seçeneğini kullan. [Claude Code ayar kapsamları](https://code.claude.com/docs/en/settings#compare-the-scope-of-each-settings-file)

Bağlantıyı kurduktan sonra Claude Code’da yeni bir oturum aç veya mevcut oturuma yeni bir mesaj gönder. Menü son gözlenen olayı gösterir. Claude beklenmedik biçimde kapanırsa son durum yeni bir olay gelene kadar kalabilir. macOS bildirim izni, menüdeki oturum listesini etkilemez.

## Geçici Git reposunda canlı doğrula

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

### Codex’e review gönder

**Review hazırla** penceresinde repo yolunu, branch’i ve inceleme kapsamını kontrol et. Bildirimdeki **Codex’e gönder** eylemi de bu pencereyi açar. [Apple bildirim eylemleri](https://developer.apple.com/documentation/usernotifications/handling-notifications-and-notification-related-actions)

#### Geçmiş sohbet

1. **Geçmiş sohbet** seçeneğini aç.
2. Codex geçmişinden aynı çalışma alanına ait sohbeti seç.
3. **Kuyruğa gönder** düğmesine bas.
4. Açılan VS Code sohbetinde review referansını bul.
5. Referansı gördüğünde **İsteği VS Code’da gördüm** düğmesine bas.
6. Codex çalışmaya başlayınca **Review’ın başladığını gördüm** düğmesine bas.

Sohbet listesi, aynı Git çalışma ağacının kökünde veya Claude oturumunun çalışma klasöründe kayıtlı sohbetleri gösterir. Daha geriye gitmek için **Daha eski sohbetler** düğmesini kullan. Kuyruk, seçilen sohbetin modelini ve izinlerini kullanır. [Codex sohbet listesi](https://learn.chatgpt.com/docs/app-server#list-threads-with-pagination--filters), [Codex CLI kuyruk komutu](https://learn.chatgpt.com/docs/developer-commands?surface=cli#codex-queue)

#### Yeni sohbet

1. **Yeni sohbet** seçeneğini seç.
2. **Yeni sohbette incele** düğmesine bas.
3. İnceleme tamamlanana kadar Agent Monitor’ü açık tut.
4. **Sohbeti VS Code’da aç** düğmesine bas.

Agent Monitor, yeni sohbeti repo klasöründe salt okunur izinlerle oluşturur. İlk inceleme turunun başlangıcını ve sonucunu Codex App Server olaylarından kaydeder. [Codex App Server](https://learn.chatgpt.com/docs/app-server#start-or-resume-a-thread)

Agent Monitor, kurulu VS Code uzantılarındaki en yeni ARM64 Codex CLI dosyasını seçer. Başka kurulum için `--codex-cli /mutlak/yol/codex` ver. Ortak bir yerel App Server kullanıyorsan `--codex-socket /mutlak/yol.sock` ver.

## Durumlar ve yerel veri

- **Çalışıyor** Claude Code bir kullanıcı isteği alınca görünür.
- **Yanıt hazır** ana oturumdaki bir yanıt turu tamamlanınca görünür.
- **Kesildi**, **Hata** ve **Oturum kapandı** ilgili hook olaylarıyla görünür.
- **Kuyruğa alındı** Codex CLI seçilen sohbet için bir kuyruk kaydı döndürünce görünür.
- **VS Code’da görüldü** ve **Review başladı** mevcut sohbetlerde kullanıcının ayrı doğrulamalarını kaydeder.
- **Review tamamlandı** yeni sohbetin inceleme turu tamamlandığında görünür.
- **Teslimat belirsiz** kuyruk onayı doğrulanamadığında görünür. Codex sohbetini kontrol et.

Varsayılan veritabanı `~/Library/Application Support/Agent Monitor/monitor.sqlite` yolundadır. Hook’lar oturum kimliğini, çalışma klasörünü, istemciyi, olay türünü ve zamanı işler. Yanıt metni ve kullanıcı isteği veritabanına yazılmaz. Aynı Stop olayını birleştirmek için yanıtın SHA-256 parmak izi ve varsa kullanıcı turu kimliği kullanılır. Oturum kimliği, aynı çalışma klasöründeki oturumları birbirinden ayırır. [Claude Code olayları](https://code.claude.com/docs/en/hooks#hook-lifecycle)

Gönderim kaydı, Codex CLI çağrısından önce atomik olarak ayrılır. Onaylanan review metni yerel CLI üzerinden mevcut Codex oturumuna gider.

## Geliştirme sırası

| Dilim | Kapsam |
| --- | --- |
| Oturumlar ve hızlı aksiyonlar | Claude Code bağlantısı kullanıcı düzeyinde kurulur. Codex ve Gemini CLI bağdaştırıcıları, desteklenen istemcilerden aynı oturum görünümüne olay ekleyecek. |
| Hesap kotası | Codex için App Server `account/rateLimits/read` kullanılacak. Claude Code’da desteklenen planlar için `statusLine` verisi değerlendirilecek. Otomatik ölçüm yoksa resmî kota ekranına bağlantı gösterilecek. Oturum token sayısı ayrı gösterilecek. |
| Kontrollü iş akışları | Proje, tetikleyici ve izin kapsamını belirleyen bir kural olacak. Otomatik review, görev başına ayrı ve salt okunur bir Codex oturumunda çalışacak. |

Codex’in kullanıcı hook’ları Codex oturum takibi için bir giriş noktasıdır. Gemini CLI kendi oturum ve turn hook’larını sağlar. Her bağdaştırıcının desteklediği istemciler ayrıca doğrulanacak. [Codex hook’ları](https://learn.chatgpt.com/docs/hooks), [Gemini CLI hook’ları](https://geminicli.com/docs/hooks/), [Codex App Server](https://learn.chatgpt.com/docs/app-server)

## Yerel test

```sh
swift test
```

Testler geçici kullanıcı ayarları ve Git repoları kullanır. Hook ekleme ve kaldırma işlemleri, eşzamanlı oturumlar, olay tekrarı ve review geçişleri doğrulanır.

Örnek bir Stop olayını ayrı bir veritabanına göndermek için aşağıdaki komutları çalıştır.

```sh
smoke="$(./scripts/prepare-smoke.sh)"
helper="$PWD/dist/Agent Monitor.app/Contents/Helpers/agent-monitor-hook"
CLAUDE_CODE_ENTRYPOINT=claude-vscode "$helper" --data-dir "$smoke/data" < "$smoke/stop.json"
open -n 'dist/Agent Monitor.app' --args --data-dir "$smoke/data"
```
