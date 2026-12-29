#!/system/bin/sh

MODDIR="${MODDIR:-${0%/*}}"

# Section headings in the device's language.
#
# This screen had no localisation at all - every heading was English regardless of the
# phone's locale, while the installer and the WebUI were translated. Headings only: the
# detail lines under them carry measured values and unit names, and translating those
# badly would make a diagnostic report misleading rather than merely foreign.
#
# Through the settings wrapper, and never trusting an error string as a locale. On the
# OnePlus 15 the cmd bridge can answer "cmd: Failure calling service settings: Failed
# transaction" with exit 0; that text matched no language, so the whole report fell back
# to English on a Russian phone.
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
_asb_loc="$(settings get system system_locales 2>/dev/null)"
case "$_asb_loc" in *[Ff]ailure*|*[Ee]xception*|*rror*|*' '*) _asb_loc="" ;; esac
[ -z "$_asb_loc" ] || [ "$_asb_loc" = "null" ] && _asb_loc="$(getprop persist.sys.locale 2>/dev/null)"
[ -n "$_asb_loc" ] || _asb_loc="$(getprop ro.product.locale 2>/dev/null)"
# system_locales is a list ("en-US,ru-RU"); the first entry is the UI language. Matching the
# whole list picked Russian on a phone whose primary language was English.
_asb_loc="${_asb_loc%%,*}"
# Count word with Slavic plural forms (fix99). "1 сессий изучено" / "2 сессий" read as
# broken Russian; a language that defines <VAR>_1 and <VAR>_2 gets one/few/many, every
# other language keeps its single form. Usage: _npl COUNT VARNAME
_npl() {
  _np_n="$1"; _np_v="$2"
  eval "_np_m=\${$_np_v:-}; _np_o=\${${_np_v}_1:-}; _np_f=\${${_np_v}_2:-}"
  case "$_np_n" in ''|*[!0-9]*) printf '%s' "$_np_m"; return ;; esac
  if [ -z "$_np_o" ]; then printf '%s' "$_np_m"; return; fi
  _np_h=$((_np_n % 100)); _np_t=$((_np_n % 10))
  if [ "$_np_h" -ge 11 ] && [ "$_np_h" -le 14 ]; then printf '%s' "$_np_m"
  elif [ "$_np_t" -eq 1 ]; then printf '%s' "$_np_o"
  elif [ "$_np_t" -ge 2 ] && [ "$_np_t" -le 4 ]; then printf '%s' "${_np_f:-$_np_m}"
  else printf '%s' "$_np_m"; fi
}
case "$(printf '%s' "$_asb_loc" | tr '[:upper:]' '[:lower:]')" in
  *ru-*|*ru_*|ru) H_AUDIO="АУДИО"; H_CAMERA="КАМЕРА"; H_MEMORY="ПАМЯТЬ"; H_NETWORK="СЕТЬ"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="СИСТЕМА"; H_IFACE="ИНТЕРФЕЙС"
                  H_SLEEP="СОН"; H_LEARN="ОБУЧЕНИЕ"; H_SMART="ЧТО ВЫУЧИЛ SMART"
                  H_GOV="РЕГУЛЯТОР ЧАСТОТ"; H_BATT="АВТО-БАТАРЕЯ"; H_LPM="МОДЕМ LPM" ;;
  *uk-*|*uk_*|uk) H_AUDIO="АУДІО"; H_CAMERA="КАМЕРА"; H_MEMORY="ПАМʼЯТЬ"; H_NETWORK="МЕРЕЖА"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="СИСТЕМА"; H_IFACE="ІНТЕРФЕЙС"
                  H_SLEEP="СОН"; H_LEARN="НАВЧАННЯ"; H_SMART="ЩО ВИВЧИВ SMART"
                  H_GOV="РЕГУЛЯТОР ЧАСТОТ"; H_BATT="АВТО-БАТАРЕЯ"; H_LPM="МОДЕМ LPM" ;;
  *de-*|*de_*|de) H_AUDIO="AUDIO"; H_CAMERA="KAMERA"; H_MEMORY="SPEICHER"; H_NETWORK="NETZWERK"
                  H_WIFI="WLAN"; H_GPS="GPS"; H_SYSTEM="SYSTEM"; H_IFACE="OBERFLÄCHE"
                  H_SLEEP="SCHLAF"; H_LEARN="LERNEN"; H_SMART="WAS SMART GELERNT HAT"
                  H_GOV="GOVERNOR"; H_BATT="AUTO-AKKU"; H_LPM="MODEM LPM" ;;
  *es-*|*es_*|es) H_AUDIO="AUDIO"; H_CAMERA="CÁMARA"; H_MEMORY="MEMORIA"; H_NETWORK="RED"
                  H_WIFI="WIFI"; H_GPS="GPS"; H_SYSTEM="SISTEMA"; H_IFACE="INTERFAZ"
                  H_SLEEP="SUEÑO"; H_LEARN="APRENDIZAJE"; H_SMART="LO QUE SMART HA APRENDIDO"
                  H_GOV="REGULADOR DE FRECUENCIA"; H_BATT="BATERÍA AUTO"; H_LPM="MÓDEM LPM" ;;
  *pt-*|*pt_*|pt) H_AUDIO="ÁUDIO"; H_CAMERA="CÂMERA"; H_MEMORY="MEMÓRIA"; H_NETWORK="REDE"
                  H_WIFI="WIFI"; H_GPS="GPS"; H_SYSTEM="SISTEMA"; H_IFACE="INTERFACE"
                  H_SLEEP="SONO"; H_LEARN="APRENDIZADO"; H_SMART="O QUE O SMART APRENDEU"
                  H_GOV="REGULADOR DE FREQUÊNCIA"; H_BATT="BATERIA AUTO"; H_LPM="MODEM LPM" ;;
  *tr-*|*tr_*|tr) H_AUDIO="SES"; H_CAMERA="KAMERA"; H_MEMORY="BELLEK"; H_NETWORK="AĞ"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="SİSTEM"; H_IFACE="ARAYÜZ"
                  H_SLEEP="UYKU"; H_LEARN="ÖĞRENME"; H_SMART="SMART NE ÖĞRENDİ"
                  H_GOV="GOVERNOR"; H_BATT="OTO PİL"; H_LPM="MODEM LPM" ;;
  *in-*|*id-*|*id_*|id) H_AUDIO="AUDIO"; H_CAMERA="KAMERA"; H_MEMORY="MEMORI"; H_NETWORK="JARINGAN"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="SISTEM"; H_IFACE="ANTARMUKA"
                  H_SLEEP="TIDUR"; H_LEARN="PEMBELAJARAN"; H_SMART="YANG DIPELAJARI SMART"
                  H_GOV="GOVERNOR"; H_BATT="BATERAI OTOMATIS"; H_LPM="MODEM LPM" ;;
  *fr-*|*fr_*|fr) H_AUDIO="AUDIO"; H_CAMERA="APPAREIL PHOTO"; H_MEMORY="MÉMOIRE"; H_NETWORK="RÉSEAU"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="SYSTÈME"; H_IFACE="INTERFACE"
                  H_SLEEP="SOMMEIL"; H_LEARN="APPRENTISSAGE"; H_SMART="CE QUE SMART A APPRIS"
                  H_GOV="RÉGULATEUR DE FRÉQUENCE"; H_BATT="BATTERIE AUTO"; H_LPM="MODEM LPM" ;;
  *hy-*|*hy_*|hy) H_AUDIO="ՁԱՅՆ"; H_CAMERA="ՏԵՍԱԽՑԻԿ"; H_MEMORY="ՀԻՇՈՂՈՒԹՅՈՒՆ"; H_NETWORK="ՑԱՆՑ"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="ՀԱՄԱԿԱՐԳ"; H_IFACE="ԻՆՏԵՐՖԵՅՍ"
                  H_SLEEP="ՔՈՒՆ"; H_LEARN="ՈՒՍՈՒՑՈՒՄ"; H_SMART="ԻՆՉ Է ՍՈՎՈՐԵԼ SMART-Ը"
                  H_GOV="ՀԱՃԱԽՈՒԹՅԱՆ ԿԱՐԳԱՎՈՐԻՉ"; H_BATT="ԱՎՏՈ ՄԱՐՏԿՈՑ"; H_LPM="ՄՈԴԵՄ LPM" ;;
  *it-*|*it_*|it) H_AUDIO="AUDIO"; H_CAMERA="FOTOCAMERA"; H_MEMORY="MEMORIA"; H_NETWORK="RETE"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="SISTEMA"; H_IFACE="INTERFACCIA"
                  H_SLEEP="SONNO"; H_LEARN="APPRENDIMENTO"; H_SMART="COSA HA IMPARATO SMART"
                  H_GOV="GOVERNOR"; H_BATT="BATTERIA AUTO"; H_LPM="MODEM LPM" ;;
  *ar-*|*ar_*|ar) H_AUDIO="الصوت"; H_CAMERA="الكاميرا"; H_MEMORY="الذاكرة"; H_NETWORK="الشبكة"
                  H_WIFI="واي فاي"; H_GPS="GPS"; H_SYSTEM="النظام"; H_IFACE="الواجهة"
                  H_SLEEP="النوم"; H_LEARN="التعلّم"; H_SMART="ما تعلّمه SMART"
                  H_GOV="منظّم التردد"; H_BATT="البطارية التلقائية"; H_LPM="مودم LPM" ;;
  zh-cn*|zh_cn*|*zh-hans*|zh) H_AUDIO="音频"; H_CAMERA="相机"; H_MEMORY="内存"; H_NETWORK="网络"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="系统"; H_IFACE="界面"
                  H_SLEEP="休眠"; H_LEARN="学习"; H_SMART="SMART 学到了什么"
                  H_GOV="频率调节器"; H_BATT="自动电池"; H_LPM="调制解调器 LPM" ;;
  *)              H_AUDIO="AUDIO"; H_CAMERA="CAMERA"; H_MEMORY="MEMORY"; H_NETWORK="NETWORK"
                  H_WIFI="WI-FI"; H_GPS="GPS"; H_SYSTEM="SYSTEM"; H_IFACE="INTERFACE"
                  H_SLEEP="SLEEP"; H_LEARN="LEARNING"; H_SMART="WHAT SMART HAS LEARNED"
                  H_GOV="GOVERNOR"; H_BATT="AUTO BATTERY"; H_LPM="MODEM LPM" ;;
esac

# Body strings, not just headings.
#
# The headings were translated and everything under them was not, which is arguably worse
# than all-English: the screen looks finished until you read a line. These are the
# sentences a user actually reads. Numbers, units and identifiers are left alone - a
# mistranslated unit turns a diagnostic into a wrong reading.
case "$(printf '%s' "$_asb_loc" | tr '[:upper:]' '[:lower:]')" in
  *ru-*|*ru_*|ru)
    M_CONF_LOW="Пока низкая — Smart здесь в основном использует безопасные значения."
    M_CONF_HIGH="Высокая — решения в этом слоте основаны на измерениях, а не на умолчаниях."
    M_DRAIN_NOSAMPLE="расход не замерялся — экран здесь включают ненадолго"
    M_AWAKE="бодрствование во сне"; M_MIN="мин"
    M_AWAKE_BAD="!! телефон не засыпает — это дороже любой настройки здесь"
    M_SLOT="Слот времени"; M_SLOT_OF="из 12"
    M_SLOT_H1="День разбит на 12 слотов, каждый учится отдельно —"
    M_SLOT_H2="в будни утром и в воскресенье вечером телефон ведёт себя по-разному."
    M_CONF="Уверенность в этом слоте"; M_SES_BANK="сессий накоплено всего"
    M_MEASURED="Измерено для этого слота"; M_TYP_PEAK="типичный пик"; M_DRAIN="расход"
    M_NORMAL="Норма для вашего телефона"
    M_ABOVE="Выше"; M_LEANS="Smart склоняется к экономии, ниже"; M_ALLOWS="разрешает чуть больше."
    M_NOTFIXED1="Это не фиксированные числа — это медиана ваших же"
    M_NOTFIXED2="12 слотов, поэтому телефон, который просто горячее, не наказывается."
    M_RIGHTNOW="Сейчас"; M_LEAN_BAT="склоняется к экономии"
    M_LEAN_PERF="склоняется к производительности"; M_LEAN_BAL="сбалансировано"
    M_TOUCH_BOOST="плюс короткий подъём при касании экрана"
    M_WATCHING="Наблюдает сейчас"; M_APP="приложение"
    M_IDLE="простой"; M_LIGHT="лёгкая нагрузка"; M_NORMAL_USE="обычная нагрузка"
    M_HEAVY="высокая нагрузка"; M_GAMING="игра"
    M_REMEMBERS="Помнит тепловое поведение приложений:"; M_APPS=""
    M_PREDICT="Прогноз времени экрана"; M_AT_RATE="при среднем расходе"
    M_NOTE_PARTIAL="Примечание: работает на неполных данных для этого слота"
    M_NOTE_NEIGHBOUR="Примечание: используется соседний слот"
    M_NOTE_NODATA="Примечание: истории пока нет — безопасные значения"
    M_DISCARDED="сессий отброшено как ненадёжные"
    M_THIS_HOUR="обычно в этот час"
    M_WARM_HERE="тепло для этого телефона — Smart склоняется к экономии"
    M_COOL_HERE="прохладно для этого телефона — Smart разрешает чуть больше"
    M_SES_LEARNED="сессий изучено"; M_DRAIN_NOW="расход по факту"; M_DRAIN_WAIT="замеряется — %s из 10 мин с включённым экраном"
    M_SES_LEARNED_1="сессия изучена"; M_SES_LEARNED_2="сессии изучено"
    M_SES_BANK_1="сессия накоплена всего"; M_SES_BANK_2="сессии накоплено всего"
    M_DISCARDED_1="сессия отброшена как ненадёжная"; M_DISCARDED_2="сессии отброшено как ненадёжные"
    M_BANKED="накоплено — Smart не управляет на этом профиле"
    M_DP0="ночь"; M_DP1="раннее утро"; M_DP2="утро"; M_DP3="день"; M_DP4="вечер"; M_DP5="поздний вечер"
    M_WEEKEND="выходной"; M_WEEKDAY="будний день"
    M_FOREGROUND="активное приложение" ;;
  *uk-*|*uk_*|uk)
    M_CONF_LOW="Поки низька — Smart тут переважно використовує безпечні значення."
    M_CONF_HIGH="Висока — рішення в цьому слоті базуються на вимірюваннях, а не на умовчаннях."
    M_DRAIN_NOSAMPLE="витрата не вимірювалась — екран тут вмикають ненадовго"
    M_AWAKE="неспання уві сні"; M_MIN="хв"
    M_AWAKE_BAD="!! телефон не засинає — це дорожче за будь-яке налаштування тут"
    M_SLOT="Слот часу"
    M_SLOT_OF="із 12"
    M_SLOT_H1="День поділено на 12 слотів, кожен вчиться окремо —"
    M_SLOT_H2="у будні вранці й у неділю ввечері телефон поводиться по-різному."
    M_CONF="Впевненість у цьому слоті"
    M_SES_BANK="сесій накопичено загалом"
    M_MEASURED="Виміряно для цього слота"
    M_TYP_PEAK="типовий пік"
    M_DRAIN="витрата"
    M_NORMAL="Норма для вашого телефона"
    M_ABOVE="Вище"
    M_LEANS="Smart схиляється до економії, нижче"
    M_ALLOWS="дозволяє трохи більше."
    M_NOTFIXED1="Це не фіксовані числа — це медіана ваших же"
    M_NOTFIXED2="12 слотів, тому телефон, який просто гарячіший, не карається."
    M_RIGHTNOW="Зараз"
    M_LEAN_BAT="схиляється до економії"
    M_LEAN_PERF="схиляється до продуктивності"
    M_LEAN_BAL="збалансовано"
    M_TOUCH_BOOST="плюс коротке підняття при дотику до екрана"
    M_WATCHING="Спостерігає зараз"
    M_APP="застосунок"
    M_IDLE="простій"
    M_LIGHT="легке навантаження"
    M_NORMAL_USE="звичайне навантаження"
    M_HEAVY="високе навантаження"
    M_GAMING="гра"
    M_REMEMBERS="Памʼятає теплову поведінку застосунків:"
    M_APPS=""
    M_PREDICT="Прогноз часу екрана"
    M_AT_RATE="за середньої витрати"
    M_NOTE_PARTIAL="Примітка: працює на неповних даних для цього слота"
    M_NOTE_NEIGHBOUR="Примітка: використовується сусідній слот"
    M_NOTE_NODATA="Примітка: історії ще немає — безпечні значення"
    M_DISCARDED="сесій відкинуто як ненадійні"
    M_THIS_HOUR="о цій годині зазвичай"
    M_WARM_HERE="тепло для цього телефона — Smart схиляється до економії"
    M_COOL_HERE="прохолодно для цього телефона — Smart дозволяє трохи більше"
    M_SES_LEARNED="сесій вивчено"
    M_SES_LEARNED_1="сесію вивчено"; M_SES_LEARNED_2="сесії вивчено"
    M_SES_BANK_1="сесію накопичено загалом"; M_SES_BANK_2="сесії накопичено загалом"
    M_DISCARDED_1="сесію відкинуто як ненадійну"; M_DISCARDED_2="сесії відкинуто як ненадійні"
    M_DRAIN_NOW="витрата зараз"; M_DRAIN_WAIT="вимірюється — %s з 10 хв з увімкненим екраном"
    M_BANKED="накопичено — Smart не керує на цьому профілі"
    M_FOREGROUND="активний застосунок"
    M_DP0="ніч"
    M_DP1="ранній ранок"
    M_DP2="ранок"
    M_DP3="день"
    M_DP4="вечір"
    M_DP5="пізній вечір"
    M_WEEKEND="вихідний"; M_WEEKDAY="будній день" ;;
  *de-*|*de_*|de)
    M_CONF_LOW="Noch niedrig - Smart nutzt hier vorwiegend sichere Standardwerte."
    M_CONF_HIGH="Hoch - Entscheidungen in diesem Fenster beruhen auf Messungen, nicht auf Standardwerten."
    M_DRAIN_NOSAMPLE="Verbrauch nicht gemessen - der Bildschirm ist hier nur kurz an"
    M_AWAKE="wach im Standby"; M_MIN="Min"
    M_AWAKE_BAD="!! das Gerät schläft nicht ein - teurer als jede Einstellung hier"
    M_SLOT="Zeitfenster"
    M_SLOT_OF="von 12"
    M_SLOT_H1="Ihr Tag ist in 12 Fenster geteilt, jedes wird separat gelernt -"
    M_SLOT_H2="an einem Werktagmorgen verhält sich ein Handy anders als am Sonntagabend."
    M_CONF="Sicherheit in diesem Fenster"
    M_SES_BANK="Sitzungen insgesamt gesammelt"
    M_MEASURED="Gemessen für dieses Fenster"
    M_TYP_PEAK="typische Spitze"
    M_DRAIN="Verbrauch"
    M_NORMAL="Normal für Ihr Gerät"
    M_ABOVE="Über"
    M_LEANS="neigt Smart zum Akku, unter"
    M_ALLOWS="erlaubt es etwas mehr."
    M_NOTFIXED1="Das sind keine festen Werte - es ist der Median Ihrer eigenen"
    M_NOTFIXED2="12 Fenster, damit ein von Natur aus wärmeres Gerät nicht bestraft wird."
    M_RIGHTNOW="Jetzt"
    M_LEAN_BAT="neigt zum Akku"
    M_LEAN_PERF="neigt zur Leistung"
    M_LEAN_BAL="ausgewogen"
    M_TOUCH_BOOST="plus kurzer Schub bei Bildschirmberührung"
    M_WATCHING="Beobachtet gerade"
    M_APP="App"
    M_IDLE="Leerlauf"
    M_LIGHT="leichte Nutzung"
    M_NORMAL_USE="normale Nutzung"
    M_HEAVY="starke Nutzung"
    M_GAMING="Spiel"
    M_REMEMBERS="Kennt das Wärmeverhalten von Apps:"
    M_APPS=""
    M_PREDICT="Geschätzte Bildschirmzeit"
    M_AT_RATE="bei durchschnittlichem Verbrauch von"
    M_NOTE_PARTIAL="Hinweis: unvollständige Daten für dieses Fenster"
    M_NOTE_NEIGHBOUR="Hinweis: Rückgriff auf ein Nachbarfenster"
    M_NOTE_NODATA="Hinweis: noch keine Historie - sichere Standardwerte"
    M_DISCARDED="Sitzung(en) als unzuverlässig verworfen"
    M_THIS_HOUR="zu dieser Stunde üblicherweise"
    M_WARM_HERE="warm für dieses Gerät - Smart neigt hier zum Akku"
    M_COOL_HERE="kühl für dieses Gerät - Smart erlaubt hier etwas mehr"
    M_SES_LEARNED="Sitzungen gelernt"
    M_DRAIN_NOW="Verbrauch jetzt"; M_DRAIN_WAIT="wird gemessen – %s von 10 min mit eingeschaltetem Bildschirm"
    M_BANKED="gesammelt - Smart steuert in diesem Profil nicht"
    M_FOREGROUND="Vordergrund"
    M_DP0="Nacht"
    M_DP1="früher Morgen"
    M_DP2="Morgen"
    M_DP3="Mittag"
    M_DP4="Nachmittag"
    M_DP5="Abend"
    M_WEEKEND="Wochenende"; M_WEEKDAY="Wochentag" ;;
  *es-*|*es_*|es)
    M_CONF_LOW="Aún baja: Smart usa aquí sobre todo valores seguros."
    M_CONF_HIGH="Alta: las decisiones en esta franja se basan en lo medido, no en valores por defecto."
    M_DRAIN_NOSAMPLE="consumo no medido - aquí la pantalla se enciende poco tiempo"
    M_AWAKE="despierto en reposo"; M_MIN="min"
    M_AWAKE_BAD="!! el teléfono no entra en suspensión - cuesta más que cualquier ajuste de aquí"
    M_SLOT="Franja horaria"
    M_SLOT_OF="de 12"
    M_SLOT_H1="Tu día se divide en 12 franjas, cada una aprendida por separado:"
    M_SLOT_H2="un teléfono se comporta distinto un martes por la mañana que un domingo por la tarde."
    M_CONF="Confianza en esta franja"
    M_SES_BANK="sesiones acumuladas en total"
    M_MEASURED="Medido para esta franja"
    M_TYP_PEAK="pico típico"
    M_DRAIN="consumo"
    M_NORMAL="Normal para tu teléfono"
    M_ABOVE="Por encima de"
    M_LEANS="Smart tiende a batería, por debajo de"
    M_ALLOWS="permite un poco más."
    M_NOTFIXED1="No son valores fijos: son la mediana de tus propias"
    M_NOTFIXED2="12 franjas, así un teléfono que simplemente calienta más no es penalizado."
    M_RIGHTNOW="Ahora"
    M_LEAN_BAT="tiende a batería"
    M_LEAN_PERF="tiende a rendimiento"
    M_LEAN_BAL="equilibrado"
    M_TOUCH_BOOST="más un impulso breve al tocar la pantalla"
    M_WATCHING="Observando ahora"
    M_APP="app"
    M_IDLE="inactivo"
    M_LIGHT="uso ligero"
    M_NORMAL_USE="uso normal"
    M_HEAVY="uso intenso"
    M_GAMING="juego"
    M_REMEMBERS="Recuerda el comportamiento térmico de apps:"
    M_APPS=""
    M_PREDICT="Tiempo de pantalla estimado"
    M_AT_RATE="con un consumo medio de"
    M_NOTE_PARTIAL="Nota: datos parciales para esta franja"
    M_NOTE_NEIGHBOUR="Nota: usando una franja vecina"
    M_NOTE_NODATA="Nota: sin historial aún - valores seguros"
    M_DISCARDED="sesión(es) descartadas por poco fiables"
    M_THIS_HOUR="a esta hora normalmente"
    M_WARM_HERE="cálido para este teléfono - Smart tiende a batería aquí"
    M_COOL_HERE="fresco para este teléfono - Smart permite un poco más aquí"
    M_SES_LEARNED="sesiones aprendidas"
    M_DRAIN_NOW="consumo ahora"; M_DRAIN_WAIT="midiendo – %s de 10 min con la pantalla encendida"
    M_BANKED="acumulado - Smart no dirige en este perfil"
    M_FOREGROUND="primer plano"
    M_DP0="noche"
    M_DP1="madrugada"
    M_DP2="mañana"
    M_DP3="mediodía"
    M_DP4="tarde"
    M_DP5="noche"
    M_WEEKEND="fin de semana"; M_WEEKDAY="día laborable" ;;
  *pt-*|*pt_*|pt)
    M_CONF_LOW="Ainda baixa: o Smart usa aqui sobretudo valores seguros."
    M_CONF_HIGH="Alta: as decisões nesta faixa baseiam-se no que foi medido, não em padrões."
    M_DRAIN_NOSAMPLE="consumo não medido - aqui a tela fica ligada pouco tempo"
    M_AWAKE="acordado em repouso"; M_MIN="min"
    M_AWAKE_BAD="!! o telefone não suspende - custa mais que qualquer ajuste daqui"
    M_SLOT="Faixa horária"
    M_SLOT_OF="de 12"
    M_SLOT_H1="Seu dia é dividido em 12 faixas, cada uma aprendida separadamente:"
    M_SLOT_H2="um telefone se comporta diferente numa manhã de semana e num domingo à noite."
    M_CONF="Confiança nesta faixa"
    M_SES_BANK="sessões acumuladas"
    M_MEASURED="Medido para esta faixa"
    M_TYP_PEAK="pico típico"
    M_DRAIN="consumo"
    M_NORMAL="Normal para seu telefone"
    M_ABOVE="Acima de"
    M_LEANS="Smart tende à bateria, abaixo de"
    M_ALLOWS="permite um pouco mais."
    M_NOTFIXED1="Não são valores fixos - são a mediana das suas próprias"
    M_NOTFIXED2="12 faixas, então um telefone naturalmente mais quente não é penalizado."
    M_RIGHTNOW="Agora"
    M_LEAN_BAT="tende à bateria"
    M_LEAN_PERF="tende ao desempenho"
    M_LEAN_BAL="equilibrado"
    M_TOUCH_BOOST="mais um impulso curto ao tocar a tela"
    M_WATCHING="Observando agora"
    M_APP="app"
    M_IDLE="ocioso"
    M_LIGHT="uso leve"
    M_NORMAL_USE="uso normal"
    M_HEAVY="uso pesado"
    M_GAMING="jogo"
    M_REMEMBERS="Lembra o comportamento térmico de apps:"
    M_APPS=""
    M_PREDICT="Tempo de tela estimado"
    M_AT_RATE="com consumo médio de"
    M_NOTE_PARTIAL="Nota: dados parciais para esta faixa"
    M_NOTE_NEIGHBOUR="Nota: usando uma faixa vizinha"
    M_NOTE_NODATA="Nota: sem histórico ainda - valores seguros"
    M_DISCARDED="sessão(ões) descartadas como não confiáveis"
    M_THIS_HOUR="nesta hora normalmente"
    M_WARM_HERE="quente para este telefone - Smart tende à bateria aqui"
    M_COOL_HERE="fresco para este telefone - Smart permite um pouco mais aqui"
    M_SES_LEARNED="sessões aprendidas"
    M_DRAIN_NOW="consumo agora"; M_DRAIN_WAIT="medindo – %s de 10 min com a tela ligada"
    M_BANKED="acumulado - Smart não dirige neste perfil"
    M_FOREGROUND="primeiro plano"
    M_DP0="noite"
    M_DP1="madrugada"
    M_DP2="manhã"
    M_DP3="meio-dia"
    M_DP4="tarde"
    M_DP5="noite"
    M_WEEKEND="fim de semana"; M_WEEKDAY="dia útil" ;;
  *tr-*|*tr_*|tr)
    M_CONF_LOW="Henüz düşük - Smart burada çoğunlukla güvenli varsayılanları kullanıyor."
    M_CONF_HIGH="Yüksek - bu dilimdeki kararlar varsayılanlara değil ölçümlere dayanıyor."
    M_DRAIN_NOSAMPLE="tüketim ölçülmedi - burada ekran kısa süre açık kalıyor"
    M_AWAKE="beklemede uyanık"; M_MIN="dk"
    M_AWAKE_BAD="!! telefon uykuya geçmiyor - buradaki her ayardan pahalıya mal oluyor"
    M_SLOT="Zaman dilimi"
    M_SLOT_OF="/ 12"
    M_SLOT_H1="Gününüz 12 dilime bölünür, her biri ayrı öğrenilir -"
    M_SLOT_H2="telefon hafta içi sabah ile pazar akşamı farklı davranır."
    M_CONF="Bu dilimdeki güven"
    M_SES_BANK="toplam oturum biriktirildi"
    M_MEASURED="Bu dilim için ölçülen"
    M_TYP_PEAK="tipik tepe"
    M_DRAIN="tüketim"
    M_NORMAL="Telefonunuz için normal"
    M_ABOVE="Üstünde"
    M_LEANS="Smart pile yönelir, altında"
    M_ALLOWS="biraz daha izin verir."
    M_NOTFIXED1="Bunlar sabit sayılar değil - kendi 12 diliminizin"
    M_NOTFIXED2="medyanı, böylece doğası gereği daha sıcak bir telefon cezalandırılmaz."
    M_RIGHTNOW="Şu anda"
    M_LEAN_BAT="pile yöneliyor"
    M_LEAN_PERF="performansa yöneliyor"
    M_LEAN_BAL="dengeli"
    M_TOUCH_BOOST="artı ekrana dokunduğunuzda kısa bir hızlanma"
    M_WATCHING="Şu an izleniyor"
    M_APP="uygulama"
    M_IDLE="boşta"
    M_LIGHT="hafif kullanım"
    M_NORMAL_USE="normal kullanım"
    M_HEAVY="yoğun kullanım"
    M_GAMING="oyun"
    M_REMEMBERS="Uygulamaların ısı davranışını hatırlıyor:"
    M_APPS=""
    M_PREDICT="Tahmini ekran süresi"
    M_AT_RATE="ortalama tüketimde"
    M_NOTE_PARTIAL="Not: bu dilim için kısmi veri"
    M_NOTE_NEIGHBOUR="Not: komşu dilime geri dönülüyor"
    M_NOTE_NODATA="Not: henüz geçmiş yok - güvenli değerler"
    M_DISCARDED="oturum güvenilmez olarak atıldı"
    M_THIS_HOUR="bu saatte genellikle"
    M_WARM_HERE="bu telefon için sıcak - Smart burada pile yönelir"
    M_COOL_HERE="bu telefon için serin - Smart burada biraz daha izin verir"
    M_SES_LEARNED="oturum öğrenildi"
    M_DRAIN_NOW="şu anki tüketim"; M_DRAIN_WAIT="ölçülüyor – ekran açıkken 10 dakikanın %s dakikası"
    M_BANKED="biriktirildi - Smart bu profilde yönetmiyor"
    M_FOREGROUND="ön planda"
    M_DP0="gece"
    M_DP1="sabaha karşı"
    M_DP2="sabah"
    M_DP3="öğle"
    M_DP4="öğleden sonra"
    M_DP5="akşam"
    M_WEEKEND="hafta sonu"; M_WEEKDAY="hafta içi" ;;
  *fr-*|*fr_*|fr)
    M_CONF_LOW="Encore faible : Smart utilise ici surtout des valeurs sûres."
    M_CONF_HIGH="Élevée : les décisions dans ce créneau reposent sur les mesures, pas sur les valeurs par défaut."
    M_DRAIN_NOSAMPLE="consommation non mesurée - l’écran reste peu allumé ici"
    M_AWAKE="éveillé en veille"; M_MIN="min"
    M_AWAKE_BAD="!! le téléphone ne se met pas en veille - cela coûte plus que tout réglage ici"
    M_SLOT="Créneau horaire"
    M_SLOT_OF="sur 12"
    M_SLOT_H1="Votre journée est découpée en 12 créneaux, appris séparément —"
    M_SLOT_H2="un téléphone ne se comporte pas pareil un mardi matin et un dimanche soir."
    M_CONF="Confiance dans ce créneau"
    M_SES_BANK="sessions accumulées au total"
    M_MEASURED="Mesuré pour ce créneau"
    M_TYP_PEAK="pic habituel"
    M_DRAIN="consommation"
    M_NORMAL="Normal pour votre téléphone"
    M_ABOVE="Au-dessus de"
    M_LEANS="Smart penche vers la batterie, en dessous de"
    M_ALLOWS="il autorise un peu plus."
    M_NOTFIXED1="Ce ne sont pas des valeurs fixes : c’est la médiane de vos propres"
    M_NOTFIXED2="12 créneaux, pour qu’un téléphone naturellement plus chaud ne soit pas pénalisé."
    M_RIGHTNOW="Maintenant"
    M_LEAN_BAT="penche vers la batterie"
    M_LEAN_PERF="penche vers les performances"
    M_LEAN_BAL="équilibré"
    M_TOUCH_BOOST="plus une brève accélération quand vous touchez l’écran"
    M_WATCHING="Observe en ce moment"
    M_APP="appli"
    M_IDLE="inactif"
    M_LIGHT="usage léger"
    M_NORMAL_USE="usage normal"
    M_HEAVY="usage intensif"
    M_GAMING="jeu"
    M_REMEMBERS="Connaît le comportement thermique de"
    M_APPS="appli(s) vues"
    M_PREDICT="Temps d’écran estimé"
    M_AT_RATE="à la consommation moyenne de"
    M_NOTE_PARTIAL="Note : données partielles pour ce créneau"
    M_NOTE_NEIGHBOUR="Note : repli sur un créneau voisin"
    M_NOTE_NODATA="Note : pas encore d’historique — valeurs sûres"
    M_DISCARDED="session(s) écartées comme peu fiables"
    M_THIS_HOUR="à cette heure, habituellement"
    M_WARM_HERE="chaud pour ce téléphone — Smart penche ici vers la batterie"
    M_COOL_HERE="frais pour ce téléphone — Smart autorise ici un peu plus"
    M_SES_LEARNED="sessions apprises"
    M_DRAIN_NOW="consommation actuelle"; M_DRAIN_WAIT="mesure en cours – %s sur 10 min écran allumé"
    M_BANKED="accumulé — Smart ne pilote pas sur ce profil"
    M_FOREGROUND="premier plan"
    M_DP0="nuit"
    M_DP1="petit matin"
    M_DP2="matin"
    M_DP3="midi"
    M_DP4="après-midi"
    M_DP5="soir"
    M_WEEKEND="week-end"; M_WEEKDAY="jour de semaine" ;;
  *hy-*|*hy_*|hy)
    M_CONF_LOW="Դեռ ցածր է — Smart-ն այստեղ հիմնականում օգտագործում է անվտանգ արժեքներ։"
    M_CONF_HIGH="Բարձր է — այս հատվածի որոշումները հիմնված են չափումների, ոչ թե լռելյայն արժեքների վրա։"
    M_DRAIN_NOSAMPLE="ծախսը չի չափվել — էկրանն այստեղ կարճ է միանում"
    M_AWAKE="արթուն քնի ժամանակ"; M_MIN="րոպե"
    M_AWAKE_BAD="!! հեռախոսը չի քնում — սա ավելի թանկ է, քան ցանկացած կարգավորում այստեղ"
    M_SLOT="Ժամային հատված"
    M_SLOT_OF="12-ից"
    M_SLOT_H1="Օրը բաժանված է 12 հատվածի, յուրաքանչյուրը սովորվում է առանձին —"
    M_SLOT_H2="հեռախոսը աշխատանքային օրվա առավոտյան և կիրակի երեկոյան իրեն այլ կերպ է պահում։"
    M_CONF="Վստահությունն այս հատվածում"
    M_SES_BANK="սեսիա ընդհանուր կուտակված"
    M_MEASURED="Չափված այս հատվածի համար"
    M_TYP_PEAK="սովորական գագաթ"
    M_DRAIN="ծախս"
    M_NORMAL="Նորմալ ձեր հեռախոսի համար"
    M_ABOVE="Բարձր"
    M_LEANS="Smart-ը թեքվում է դեպի մարտկոց, ցածր"
    M_ALLOWS="թույլ է տալիս մի փոքր ավելին։"
    M_NOTFIXED1="Սրանք ֆիքսված թվեր չեն — դա ձեր իսկ 12 հատվածների"
    M_NOTFIXED2="միջինն է, որպեսզի բնականից տաք հեռախոսը չպատժվի։"
    M_RIGHTNOW="Հիմա"
    M_LEAN_BAT="թեքվում է դեպի մարտկոց"
    M_LEAN_PERF="թեքվում է դեպի արտադրողականություն"
    M_LEAN_BAL="հավասարակշռված"
    M_TOUCH_BOOST="գումարած կարճ արագացում էկրանին հպվելիս"
    M_WATCHING="Հիմա հետևում է"
    M_APP="հավելված"
    M_IDLE="պարապ"
    M_LIGHT="թեթև ծանրաբեռնվածություն"
    M_NORMAL_USE="սովորական ծանրաբեռնվածություն"
    M_HEAVY="բարձր ծանրաբեռնվածություն"
    M_GAMING="խաղ"
    M_REMEMBERS="Հիշում է հավելվածների ջերմային վարքը՝"
    M_APPS=""
    M_PREDICT="Էկրանի կանխատեսվող ժամանակ"
    M_AT_RATE="միջին ծախսի դեպքում՝"
    M_NOTE_PARTIAL="Նշում. այս հատվածի համար տվյալները թերի են"
    M_NOTE_NEIGHBOUR="Նշում. օգտագործվում է հարևան հատվածը"
    M_NOTE_NODATA="Նշում. պատմություն դեռ չկա — անվտանգ արժեքներ"
    M_DISCARDED="սեսիա մերժվել է որպես անվստահելի"
    M_THIS_HOUR="այս ժամին սովորաբար"
    M_WARM_HERE="տաք է այս հեռախոսի համար — Smart-ը թեքվում է դեպի մարտկոց"
    M_COOL_HERE="զով է այս հեռախոսի համար — Smart-ը թույլ է տալիս մի փոքր ավելին"
    M_SES_LEARNED="սեսիա սովորված"
    M_DRAIN_NOW="ծախսը հիմա"; M_DRAIN_WAIT="չափվում է – %s 10 րոպեից՝ միացված էկրանով"
    M_BANKED="կուտակված — Smart-ը այս պրոֆիլում չի կառավարում"
    M_FOREGROUND="ակտիվ հավելված"
    M_DP0="գիշեր"
    M_DP1="վաղ առավոտ"
    M_DP2="առավոտ"
    M_DP3="կեսօր"
    M_DP4="ցերեկ"
    M_DP5="երեկո"
    M_WEEKEND="հանգստյան օր"; M_WEEKDAY="աշխատանքային օր" ;;
  *it-*|*it_*|it)
    M_CONF_LOW="Ancora bassa: qui Smart usa soprattutto valori sicuri."
    M_CONF_HIGH="Alta: le decisioni in questa fascia si basano su ciò che ha misurato, non sui valori predefiniti."
    M_DRAIN_NOSAMPLE="consumo non misurato - qui lo schermo resta acceso poco"
    M_AWAKE="sveglio in standby"; M_MIN="min"
    M_AWAKE_BAD="!! il telefono non va in sospensione - costa più di qualsiasi impostazione qui"
    M_SLOT="Fascia oraria"
    M_SLOT_OF="di 12"
    M_SLOT_H1="La giornata è divisa in 12 fasce, ognuna appresa separatamente:"
    M_SLOT_H2="un telefono si comporta diversamente un martedì mattina e una domenica sera."
    M_CONF="Affidabilità in questa fascia"
    M_SES_BANK="sessioni accumulate in totale"
    M_MEASURED="Misurato per questa fascia"
    M_TYP_PEAK="picco tipico"
    M_DRAIN="consumo"
    M_NORMAL="Normale per il tuo telefono"
    M_ABOVE="Sopra"
    M_LEANS="Smart tende alla batteria, sotto"
    M_ALLOWS="concede un po\u2019 di più."
    M_NOTFIXED1="Non sono valori fissi: sono la mediana delle tue"
    M_NOTFIXED2="12 fasce, così un telefono naturalmente più caldo non viene penalizzato."
    M_RIGHTNOW="Adesso"
    M_LEAN_BAT="tende alla batteria"
    M_LEAN_PERF="tende alle prestazioni"
    M_LEAN_BAL="bilanciato"
    M_TOUCH_BOOST="più una breve spinta quando tocchi lo schermo"
    M_WATCHING="Sta osservando"
    M_APP="app"
    M_IDLE="inattivo"
    M_LIGHT="uso leggero"
    M_NORMAL_USE="uso normale"
    M_HEAVY="uso intenso"
    M_GAMING="gioco"
    M_REMEMBERS="Ricorda il comportamento termico delle app:"
    M_APPS=""
    M_PREDICT="Tempo schermo stimato"
    M_AT_RATE="al consumo medio di"
    M_NOTE_PARTIAL="Nota: dati parziali per questa fascia"
    M_NOTE_NEIGHBOUR="Nota: si usa una fascia vicina"
    M_NOTE_NODATA="Nota: nessuno storico - valori sicuri"
    M_DISCARDED="sessioni scartate perché inaffidabili"
    M_THIS_HOUR="a quest\u2019ora di solito"
    M_WARM_HERE="caldo per questo telefono - Smart tende alla batteria qui"
    M_COOL_HERE="fresco per questo telefono - Smart concede un po\u2019 di più qui"
    M_SES_LEARNED="sessioni apprese"
    M_DRAIN_NOW="consumo ora"; M_DRAIN_WAIT="in misura – %s di 10 min a schermo acceso"
    M_BANKED="accumulato - Smart non guida in questo profilo"
    M_FOREGROUND="in primo piano"
    M_DP0="notte"
    M_DP1="mattino presto"
    M_DP2="mattina"
    M_DP3="mezzogiorno"
    M_DP4="pomeriggio"
    M_DP5="sera"
    M_WEEKEND="fine settimana"; M_WEEKDAY="giorno feriale" ;;
  *ar-*|*ar_*|ar)
    M_CONF_LOW="لا تزال منخفضة — يستخدم Smart هنا القيم الآمنة غالبًا."
    M_CONF_HIGH="عالية — القرارات في هذه الفترة مبنية على ما قِيس، لا على القيم الافتراضية."
    M_DRAIN_NOSAMPLE="الاستهلاك لم يُقَس — الشاشة هنا تعمل لفترات قصيرة"
    M_AWAKE="مستيقظ أثناء النوم"; M_MIN="دقيقة"
    M_AWAKE_BAD="!! الهاتف لا يدخل السبات — هذا أغلى من أي إعداد هنا"
    M_SLOT="الفترة الزمنية"
    M_SLOT_OF="من 12"
    M_SLOT_H1="يومك مقسّم إلى 12 فترة، كل واحدة تُتعلَّم على حدة —"
    M_SLOT_H2="الهاتف يتصرف صباح يوم عمل بشكل مختلف عن مساء الأحد."
    M_CONF="الثقة في هذه الفترة"
    M_SES_BANK="جلسة مُجمّعة إجمالاً"
    M_MEASURED="المُقاس لهذه الفترة"
    M_TYP_PEAK="الذروة المعتادة"
    M_DRAIN="الاستهلاك"
    M_NORMAL="المعتاد لهاتفك"
    M_ABOVE="فوق"
    M_LEANS="يميل Smart إلى البطارية، وتحت"
    M_ALLOWS="يسمح بقليل إضافي."
    M_NOTFIXED1="هذه ليست أرقامًا ثابتة — إنها وسيط فتراتك"
    M_NOTFIXED2="الاثنتي عشرة، فالهاتف الأسخن بطبيعته لا يُعاقَب."
    M_RIGHTNOW="الآن"
    M_LEAN_BAT="يميل إلى البطارية"
    M_LEAN_PERF="يميل إلى الأداء"
    M_LEAN_BAL="متوازن"
    M_TOUCH_BOOST="بالإضافة إلى دفعة قصيرة عند لمس الشاشة"
    M_WATCHING="يراقب الآن"
    M_APP="التطبيق"
    M_IDLE="خامل"
    M_LIGHT="استخدام خفيف"
    M_NORMAL_USE="استخدام عادي"
    M_HEAVY="استخدام مكثف"
    M_GAMING="لعبة"
    M_REMEMBERS="يتذكر السلوك الحراري للتطبيقات:"
    M_APPS=""
    M_PREDICT="وقت الشاشة المتوقع"
    M_AT_RATE="بمعدل الاستهلاك المتوسط"
    M_NOTE_PARTIAL="ملاحظة: بيانات جزئية لهذه الفترة"
    M_NOTE_NEIGHBOUR="ملاحظة: يُستخدم فترة مجاورة"
    M_NOTE_NODATA="ملاحظة: لا يوجد سجل بعد — قيم آمنة"
    M_DISCARDED="جلسة استُبعدت لعدم موثوقيتها"
    M_THIS_HOUR="في هذه الساعة عادةً"
    M_WARM_HERE="دافئ لهذا الهاتف — يميل Smart إلى البطارية هنا"
    M_COOL_HERE="بارد لهذا الهاتف — يسمح Smart بقليل إضافي هنا"
    M_SES_LEARNED="جلسة تم تعلمها"
    M_DRAIN_NOW="الاستهلاك الآن"; M_DRAIN_WAIT="قيد القياس – %s من 10 دقائق والشاشة مضاءة"
    M_BANKED="مُجمَّع — Smart لا يتحكم في هذا الملف"
    M_FOREGROUND="التطبيق النشط"
    M_DP0="ليل"
    M_DP1="فجر"
    M_DP2="صباح"
    M_DP3="ظهر"
    M_DP4="بعد الظهر"
    M_DP5="مساء"
    M_WEEKEND="عطلة"; M_WEEKDAY="يوم عمل" ;;
  zh-cn*|zh_cn*|*zh-hans*|zh)
    M_CONF_LOW="仍然较低 —— Smart 在这里主要使用安全默认值。"
    M_CONF_HIGH="较高 —— 这个时段的决策依据实测数据，而非默认值。"
    M_DRAIN_NOSAMPLE="未测量耗电 —— 这个时段屏幕只会短暂点亮"
    M_AWAKE="休眠时唤醒占比"; M_MIN="分钟"
    M_AWAKE_BAD="!! 手机没有真正休眠 —— 这比这里任何设置都更耗电"
    M_SLOT="时段"
    M_SLOT_OF="/ 12"
    M_SLOT_H1="一天分为 12 个时段，每段单独学习 ——"
    M_SLOT_H2="手机在工作日早晨和周日晚上的表现并不相同。"
    M_CONF="该时段的置信度"
    M_SES_BANK="已累计会话"
    M_MEASURED="该时段的实测值"
    M_TYP_PEAK="典型峰值"
    M_DRAIN="耗电"
    M_NORMAL="你的手机正常范围"
    M_ABOVE="高于"
    M_LEANS="Smart 偏向省电，低于"
    M_ALLOWS="则放宽一些。"
    M_NOTFIXED1="这些不是固定数值，而是你自己 12 个时段的"
    M_NOTFIXED2="中位数，因此天生偏热的手机不会被惩罚。"
    M_RIGHTNOW="当前"
    M_LEAN_BAT="偏向省电"
    M_LEAN_PERF="偏向性能"
    M_LEAN_BAL="平衡"
    M_TOUCH_BOOST="触摸屏幕时还有短暂提速"
    M_WATCHING="正在观察"
    M_APP="应用"
    M_IDLE="空闲"
    M_LIGHT="轻度使用"
    M_NORMAL_USE="一般使用"
    M_HEAVY="重度使用"
    M_GAMING="游戏"
    M_REMEMBERS="已记住这些应用的发热特性："
    M_APPS=""
    M_PREDICT="预计亮屏时间"
    M_AT_RATE="按平均耗电"
    M_NOTE_PARTIAL="注意：该时段数据不完整"
    M_NOTE_NEIGHBOUR="注意：改用相邻时段"
    M_NOTE_NODATA="注意：暂无历史 —— 使用安全默认值"
    M_DISCARDED="个会话因不可靠被丢弃"
    M_THIS_HOUR="这个时间通常"
    M_WARM_HERE="对这台手机偏热 —— Smart 在此偏向省电"
    M_COOL_HERE="对这台手机偏凉 —— Smart 在此放宽一些"
    M_SES_LEARNED="已学习会话"
    M_DRAIN_NOW="当前耗电"; M_DRAIN_WAIT="测量中 – 亮屏 %s/10 分钟"
    M_BANKED="已累计 —— Smart 在此配置下不参与调度"
    M_FOREGROUND="前台应用"
    M_DP0="夜间"
    M_DP1="清晨"
    M_DP2="上午"
    M_DP3="中午"
    M_DP4="下午"
    M_DP5="晚上"
    M_WEEKEND="周末"; M_WEEKDAY="工作日" ;;
  *)
    M_CONF_LOW="Still low - Smart is mostly using safe defaults here."
    M_CONF_HIGH="High - decisions here are driven by what it measured, not defaults."
    M_DRAIN_NOSAMPLE="drain not measured - the screen is only on briefly here"
    M_AWAKE="awake while asleep"; M_MIN="min"
    M_AWAKE_BAD="!! the phone is not suspending - this costs more than any setting here"
    M_SLOT="Time slot"; M_SLOT_OF="of 12"
    M_SLOT_H1="Your day is split into 12 slots, each learned separately -"
    M_SLOT_H2="a phone behaves differently on a weekday morning than on a Sunday evening."
    M_CONF="Confidence in this slot"; M_SES_BANK="sessions banked overall"
    M_MEASURED="Measured for this slot"; M_TYP_PEAK="typical peak"; M_DRAIN="drain"
    M_NORMAL="Normal for your phone"
    M_ABOVE="Above"; M_LEANS="Smart leans to battery, below"; M_ALLOWS="it allows a little more."
    M_NOTFIXED1="These are not fixed numbers - they are the median of your own"
    M_NOTFIXED2="12 slots, so a phone that simply runs hotter is not punished for it."
    M_RIGHTNOW="Right now"; M_LEAN_BAT="leaning to battery"
    M_LEAN_PERF="leaning to performance"; M_LEAN_BAL="balanced"
    M_TOUCH_BOOST="plus a short boost when you touch the screen"
    M_WATCHING="Watching now"; M_APP="app"
    M_IDLE="idle"; M_LIGHT="light use"; M_NORMAL_USE="normal use"
    M_HEAVY="heavy use"; M_GAMING="gaming"
    M_REMEMBERS="Remembers the heat behaviour of"; M_APPS="app(s) it has seen"
    M_PREDICT="Predicted screen time left"; M_AT_RATE="at the average drain of"
    M_NOTE_PARTIAL="Note: running on partial data for this slot"
    M_NOTE_NEIGHBOUR="Note: falling back to a neighbouring slot"
    M_NOTE_NODATA="Note: no usable history yet - safe defaults in use"
    M_DISCARDED="session(s) were discarded as unreliable"
    M_THIS_HOUR="this hour usually"
    M_WARM_HERE="warm for this phone - Smart leans to battery here"
    M_COOL_HERE="cool for this phone - Smart allows a little more here"
    M_SES_LEARNED="sessions learned"; M_DRAIN_NOW="drain now"; M_DRAIN_WAIT="measuring – %s of 10 min with the screen on"
    M_BANKED="banked - Smart not steering on this profile"
    M_DP0="night"; M_DP1="early morning"; M_DP2="morning"; M_DP3="midday"; M_DP4="afternoon"; M_DP5="evening"
    M_WEEKEND="weekend"; M_WEEKDAY="weekday"
    M_FOREGROUND="foreground" ;;
esac

# The "watching now" flags. They sit inside the translated learning block and were the last
# English phrases in it - "this app runs hot" in the middle of a Russian sentence.
case "$(printf '%s' "$_asb_loc" | tr '[:upper:]' '[:lower:]')" in
  *ru-*|*ru_*|ru)
    M_W_HOT="это приложение греет телефон"; M_W_VETO="тепловой запрет: сдерживается из-за нагрева"
    M_W_SLEEP="окно сна: минимум активности"; M_W_LOWBAT="низкий заряд: экономия"
    M_W_CHG="на зарядке: запас мощности, пока прохладно" ;;
  *uk-*|*uk_*|uk)
    M_W_HOT="цей застосунок гріє телефон"; M_W_VETO="тепловий запобіжник: стримується через нагрів"
    M_W_SLEEP="вікно сну: мінімум активності"; M_W_LOWBAT="низький заряд: економія"
    M_W_CHG="на зарядці: запас потужності, поки прохолодно" ;;
  *de-*|*de_*|de)
    M_W_HOT="diese App heizt das Telefon auf"; M_W_VETO="Hitzesperre aktiv: bremst wegen Wärme"
    M_W_SLEEP="Schlaffenster: minimale Aktivität"; M_W_LOWBAT="Akku niedrig: Sparen"
    M_W_CHG="lädt: mehr Reserve, solange kühl" ;;
  *es-*|*es_*|es)
    M_W_HOT="esta app calienta el teléfono"; M_W_VETO="veto térmico: se contiene por el calor"
    M_W_SLEEP="ventana de sueño: actividad mínima"; M_W_LOWBAT="batería baja: ahorro"
    M_W_CHG="cargando: más margen mientras esté fresco" ;;
  *pt-*|*pt_*|pt)
    M_W_HOT="este app aquece o telefone"; M_W_VETO="veto térmico: contendo por causa do calor"
    M_W_SLEEP="janela de sono: atividade mínima"; M_W_LOWBAT="bateria baixa: economia"
    M_W_CHG="carregando: mais folga enquanto estiver frio" ;;
  *tr-*|*tr_*|tr)
    M_W_HOT="bu uygulama telefonu ısıtıyor"; M_W_VETO="ısı vetosu: sıcaklık nedeniyle kısılıyor"
    M_W_SLEEP="uyku penceresi: asgari etkinlik"; M_W_LOWBAT="pil düşük: tasarruf"
    M_W_CHG="şarjda: serinken ek pay" ;;
  *in-*|*id-*|*id_*|id)
    M_W_HOT="aplikasi ini membuat ponsel panas"; M_W_VETO="veto termal: ditahan karena panas"
    M_W_SLEEP="jendela tidur: aktivitas minimal"; M_W_LOWBAT="baterai rendah: hemat"
    M_W_CHG="mengisi daya: ruang ekstra selama masih dingin" ;;
  *fr-*|*fr_*|fr)
    M_W_HOT="cette app fait chauffer le téléphone"; M_W_VETO="veto thermique : bridé à cause de la chaleur"
    M_W_SLEEP="fenêtre de sommeil : activité minimale"; M_W_LOWBAT="batterie faible : économie"
    M_W_CHG="en charge : plus de marge tant qu'il reste frais" ;;
  *hy-*|*hy_*|hy)
    M_W_HOT="այս հավելվածը տաքացնում է հեռախոսը"; M_W_VETO="ջերմային արգելք՝ զսպվում է տաքացման պատճառով"
    M_W_SLEEP="քնի պատուհան՝ նվազագույն ակտիվություն"; M_W_LOWBAT="ցածր լիցք՝ խնայողություն"
    M_W_CHG="լիցքավորվում է՝ լրացուցիչ պաշար, քանի դեռ սառն է" ;;
  *it-*|*it_*|it)
    M_W_HOT="questa app scalda il telefono"; M_W_VETO="veto termico: frena per il calore"
    M_W_SLEEP="finestra di sonno: attività minima"; M_W_LOWBAT="batteria bassa: risparmio"
    M_W_CHG="in carica: più margine finché è fresco" ;;
  *ar-*|*ar_*|ar)
    M_W_HOT="هذا التطبيق يسخّن الهاتف"; M_W_VETO="حظر حراري: تقييد بسبب الحرارة"
    M_W_SLEEP="نافذة النوم: أدنى نشاط"; M_W_LOWBAT="بطارية منخفضة: توفير"
    M_W_CHG="قيد الشحن: هامش إضافي ما دام باردًا" ;;
  zh-cn*|zh_cn*|*zh-hans*|zh)
    M_W_HOT="此应用发热较大"; M_W_VETO="温控否决：因发热而收敛"
    M_W_SLEEP="睡眠时段：最低活动"; M_W_LOWBAT="电量低：省电"
    M_W_CHG="充电中：温度低时放宽余量" ;;
  *)
    M_W_HOT="this app runs hot"; M_W_VETO="thermal veto ACTIVE - holding back for heat"
    M_W_SLEEP="sleep window - minimal activity"; M_W_LOWBAT="low battery - saving"
    M_W_CHG="charging - extra headroom while cool" ;;
esac

# Every other line of the report, as printf formats.
#
# The headings, the learning block and the watch flags were translated; the remaining ~150
# lines - governor state, audio, camera, network, sleep, system, the NOT APPLIED list - were
# English on every phone, so a Russian report was a Russian heading over an English body.
# These are the English defaults; runtime/i18n/action_<lang>.sh overrides any of them.
# Each value is a printf FORMAT: %s marks a value, a literal percent sign is written %%.
# Numbers, units, file paths and config values stay as they are - they are what a user
# compares against the WebUI and the diag report.
T_SMART_HDR="Smart · slot %s/12 · %s (%s) · conf %s%%"
T_PROFILE_SMART="Profile: %s (Smart picks caps within it)"
T_PROFILE_MANUAL="Profile: %s (manual — Smart off)"
T_PROFILE_STOCK="Profile: %s — the ASB governor is stopped: CPU/GPU limits, throttling and night quiet are the ROM's own"
T_ZY_HEAD="Zygisk · ASB link: %s"
T_ST_HEAD="ASB STACK & MODS"
T_ST_KRN="kernel %s · KRILIKD, %s components: %s"
T_ST_KRN_OTHER="kernel %s · not KRILIKD (the Kernel page lists what it would add)"
T_ST_ROOT="root: %s"
T_ST_ZYG="Zygisk: %s %s"
T_ST_CHANGED="your changes: %s of %s settings differ from ASB's defaults"
T_ST_SAME="settings: all %s at ASB's defaults"
T_ST_EXP="experiments on: %s"
T_ST_X_TOUCH="touch rate %s"
T_ST_X_DOZE="deep sleep extreme"
T_ST_X_FREEZE="cached apps freezer"
T_ST_X_RING="maker's effect on ringtones"
T_ST_BATT="battery: %s%% of design capacity (charge controller estimate) · %s cycles"
T_ST_BATT_NC="battery: %s%% of design capacity (charge controller estimate)"
T_ZY_EVIDENCE="Evidence: %s · live processes %s · events %s · spawn %s"
T_ZY_FEATURES="Options: observer %s · hints %s · cold start %s · ledger %s · allowlist %s"
T_ZY_POLICY="Policy: %s · installed ABI %s"
T_ZY_POL_OK="applied by the observer"
T_ZY_POL_WAIT="waiting for the observer to confirm"
T_ZY_COST="Observer IPC: %s ms CPU · %s wakeups · observed-app RSS %s MB (not pure ASB cost)"
T_ZY_ON="on"
T_ZY_OFF="off"
T_ZY_CONNECTED="Connected"
T_ZY_CONFIRMED="Channel confirmed"
T_ZY_WAITING="Waiting for a selected process"
T_ZY_IDLE="Enabled · nothing selected"
T_ZY_STALE="No fresh evidence"
T_ZY_QUIET="Channel confirmed · quiet (no app started recently)"
T_ZY_SAFE="Safe mode"
T_ZY_DISABLED="Disabled"
T_ZY_REJECTED="Companion rejected events"
T_ZY_DEGRADED="Degraded · events rejected"
T_ZY_REFUSED="Refused frames: %s · reasons %s · authenticated by credentials %s / peer %s"
T_ZY_UNKNOWN="Status unknown"
T_ZY_AUTO="Automatic setup: on · observation list selected from user apps and usage history"
T_LEAN_NOW="Battery lean: %s%% now"
T_LEAN_TILT=" (your tilt: +%s%% of the remaining way to Battery)"
T_TILT_ONLY="Battery tilt: %s%%"
T_THROTTLE_TEMP="Throttling temperature: %s°C (default 65)"
T_CFG_REFUSED="Governor refused governor.conf (code %s): it runs built-in values, not your settings - send asbdiag"
T_SAFE_MODE="SAFE MODE: governor disabled (%s)"
T_RECOVERY="Recovery: %s restart(s) — %s"
T_HOT="🔥 hot"
T_CPU_BATT="%s°C CPU  ·  %s°C battery"
T_CPU_ONLY="%s°C CPU"
T_CHARGING="⚡ charging"
T_FULL="⚡ full, on charger"
T_HELD="⚡ on charger, charging paused (battery protection)"
T_AUTO_BAT_ACTIVE="Auto-battery active"
T_NQ_ACTIVE="Night-quiet active"
T_FB1="daypart fallback"
T_FB2="class fallback"
T_FB3="global fallback"
T_FB4="cold start (safe default)"
T_LEARNING_FB="Learning: %s"
T_NIGHT_SAFE="Night-safe override active"
T_VETO_ACTIVE="Thermal veto active"
T_ETA_CHG="Time to 0%%: not estimated while charging"
T_ETA="Time to 0%% %s"
T_ETA_MEASURED="(actual drain %s)"
T_ETA_HEUR="(heuristic)"
T_ETA_AVG="(estimate from recent sessions %s)"
T_ETA_SLOT="(estimate for this hour %s)"
T_ETA_METER="(average of this profile with the screen on: %s over %s min)"
T_ETA_NOW="right now: %s%%/h over the last %s min with the screen on"
T_ETA_SCREEN="~%sh %sm"
T_ETA_IDLE_MEAS="idle figure measured: %s%%/h with the screen off"
T_ETA_IDLE_N=" (from %s screen-off window(s) of 1 h+)"
T_ETA_LINE="~%sh %sm screen on  ·  ~%sh %sm idle"
T_ETA_LINE_CAP="~%sh %sm screen on  ·  > 72h idle"
T_CUR_SCALE="battery current sensor reads x%s of the real drain (%s measurements) - mA values on this phone are understated"
T_CUR_SCALE_LOW="battery current sensor reads about %s× low (%s measurements) - mA values on this phone are understated"
T_GS_DEEP="deep idle"
T_GS_LIGHT="light idle"
T_GS_MOD="moderate load"
T_GS_HEAVY="heavy load"
T_GS_SUST="sustained load (thermal rail)"
T_GS_GAME="gaming"
T_STATE="state: %s"
T_STATE_FOR="state: %s for %ss"
T_CEIL_VENDOR="CPU ceiling: vendor is stricter right now - ASB yields, no cap fight"
T_CEIL_SHELL="CPU ceiling: set outside the governor (profile script)"
T_CEIL_ASB="CPU ceiling: set by ASB"
T_CPR_PROFILE="profile rail"
T_CPR_ENV="efficiency envelope"
T_CPR_HEAT="heat budget (%s)"
T_CPR_FLOOR="efficiency rail asked %s MHz - the responsiveness floor keeps it higher"
T_CPR_TAIL="a lift or burst has just ended - the ceiling comes down on the next pass (the rail asks %s MHz)"
T_PRIME_CEIL="prime ceiling: %s MHz · %s"
T_BURST_ON="⚡ burst boost ACTIVE - prime lifted for heavy work (max 20 s)"
T_BURST_N="burst boosts this session: %s"
T_BURST_MID="  + middle cluster lifted too (this SoC has more than two clusters)"
T_UNLOCK_N="unlock lift this session: %s (ceilings raised for %s s after a wake)"
T_ALSO="also: %s"
T_G_LIFT="lift %s%% of each cluster"
T_G_PERF_CEIL="performance ceiling %s%%"
T_G_THERM_ROM="throttling point: ROM"
T_G_NO_ESCAPE="no prime lift"
T_G_ESCAPE_T="prime lift %s s, pause %s s"
T_G_MEDIA_GUARD="media guard"
T_G_NO_CHARGE="charge-aware mode off"
T_G_NO_AUTOBAT="auto battery profile off"
T_G_GAME_BAT="game mode allowed on Battery"
T_G_WALT_ROM="scheduler window: ROM, per refresh rate"
T_NIGHT_AWAKE="night slot, screen on: leaning no harder than in your evening"
T_HEADROOM="CPU headroom %s%%"
T_SENS_OK="temp sensor: verified"
T_SENS_UNV="temp sensor: unverified"
T_THERMAL_N="🔥 thermal %s"
T_COOLDOWN="❄️ cooldown clamp: screen off, die still warm - caps at hardware minimum"
T_VC_UNUSED="vendor ceiling above ASB's in %s checks - the clock never went above ASB's limit, so it cost nothing"
T_VC_USED="vendor ceiling above ASB's in %s checks - the clock really ran above ASB's limit in %s of them"
T_TIER_STRONG="strong"
T_TIER_ACTIVE="active"
T_TIER_LEARN="learning"
T_A_PROFILE="%s profile"
T_A_DAC="hi-fi DAC"
T_A_LOUD="loudness: %s"
T_A_DSPGAIN="DSP +%s dB"
T_A_BTVOL="BT volume: phone drives gain (independent scales)"
T_A_DSP_OUTOFF="DSP: off (DSP Outputs = off) - its sliders are kept"
T_A_LIMIT_OFF="headphone volume limit: off (Android confirms)"
T_A_LIMIT_ON="headphone volume limit: still on in Android - reboot once to remove it"
T_A_LIMIT_PROP="Volume alert property: audio.safemedia.bypass=true - Android state not readable"
T_A_LIMIT_WAIT="Volume alert: bypass property is not live yet - reboot once"
T_A_RS_OK="resampler: %s (active)"
T_A_RS_WAIT="resampler: %s - takes effect after the next reboot"
T_A_VS_OK="media volume: %s steps (Android confirms)"
T_A_VS_IGN="media volume: %s steps - this ROM ignores the %s asked for"
T_A_VS_WAIT="media volume: %s steps - takes effect after the next reboot"
T_A_COMP_OFF="compressor: off  ·  limiter only"
T_A_COMP_ON="compressor: on  ·  6:1 above -24 dBFS"
T_A_BASS="bass shelf: +%s dB @ 90 Hz"
T_A_VOICE="voice tone: level %s (+%s dB @ 350 Hz, -%s dB @ 3 kHz)"
T_A_WIDTH="stereo width: level %s (sides +%s%% above 180 Hz, centre untouched)"
T_A_DSPF="DSP filters: %s"
T_A_CLARITY="clarity +%s dB above 6.5 kHz"
T_A_RUMBLE="sub-bass cut below %s Hz"
T_A_HEADROOM="output headroom -%s dB"
T_A_BT="Bluetooth: %s"
T_A_BT_OFF_ON="audio offload forced on"
T_A_BT_OFF_OFF="audio offload off"
T_A_BT_STABLE="link stability mode"
T_A_LIB="libz_asbdsp: 64-bit %s  ·  32-bit %s  ·  ABI %s"
T_A_REG="effect registered in: %s"
T_A_STATUS="DSP status: requested +%sdB · live +%sdB · enabled=%s · attacher %s · registered %s"
T_A_ALL="all"
T_A_ON_PROC="works on: %s · now playing on %s → processed"
T_A_ON_NOT="works on: %s · now playing on %s → not processed (by your choice)"
T_A_ON_ROUTE="works on: %s · current route %s"
T_A_ON_NONE="works on: %s · now playing on %s → not processing, effect not created"
T_A_HEAT="gain lowered for heat: battery %s °C, speaker · full again below 40 °C"
T_A_SUSP="paused by Android: an app has its own sound effect on this output"
T_A_ON_STRAND="works on: %s · now playing on %s → NOT processed: the effect stayed on another output (%s) while the music plays on %s at %s Hz; ASB re-attaches it a few seconds after playback starts"
T_A_ON_STRAND_OS="works on: %s · now playing on %s → NOT processed: Android keeps the effect on another output (%s) while this sound plays on %s at %s Hz; re-attaching did not change that on this phone"
T_A_ON_DIRECT="works on: %s · now playing on %s → NOT processed: the music goes to a direct %s Hz output (%s), and Android lets no effect into it; set the player's output rate to Auto / 48 kHz (Poweramp: Hi-Res driver, rate Auto) - then the music goes through the mixer and the DSP; AAudio and 192 kHz direct output bypass it, the Bluetooth codec still carries 192 kHz"
T_A_ON_OFFLOAD="works on: %s · now playing on %s → NOT processed yet: the player sends the music to the hardware offload path (%s Hz), which takes no effect; ASB turns offload off for music while the DSP is on, so the next track (or after pause/play) goes through the DSP"
T_A_LAT_HEAD="DSP at the last music starts (newest first; seen within = how long a start can go unnoticed):"
T_A_LAT_ROW="%s · %s · seen within %s s · %s"
T_A_LAT_READY="the effect was already on the music"
T_A_LAT_SIG="effect on the music %s s after the start was seen (woken by ASB)"
T_A_LAT_MOVED="effect on the music %s s after the start was seen (Android moved it)"
T_A_LAT_RESTART="effect on the music %s s after the start was seen (ASB restarted the effect)"
T_A_LAT_OFFLOAD="effect on the music %s s after the start was seen (hardware offload turned off)"
T_A_LAT_DIRECT="direct output: Android lets no effect in"
T_A_LAT_OFF="not processed (DSP off or this output not selected)"
T_A_LAT_STOP="the music stopped before the check"
T_A_LAT_FAIL="the effect did NOT reach the music (%s)"
T_C_LEVEL="processing level %s"
T_C_APPS="%s retouch apps"
T_C_CFG="retouch config: %s"
T_C_AGGR="aggressive tone"
T_C_INJ="inject: %s"
T_C_GRAIN="film grain: %s/10 (3 = stock)"
T_C_CONTR="contrast & colour depth: %s/10 (3 = stock)"
T_C_PORT="portrait AI: %s/6 (ships off)"
T_C_HOLD="hold ACTIVE · interactive caps held, cpuset + uclamp lifted"
T_C_LOW="macro / low-light sharpening: %s/10"
T_C_NOHOLD="performance hold while the camera runs: off"
T_C_NOTLIVE="⚠️  grade NOT on the live file (still stock values)"
T_C_LIVE="✅ live file graded: BlendWeight [%s]"
T_M_BG="bg trim: level %s"
T_M_BG_ASSAFE="(smart: idle apps only, no hard steps)"
T_M_SWAP="swappiness %s"
T_M_FREE="%s MB free"
T_M_ZRAM="zram %s MB used"
T_M_ZRATIO="compressed %s×"
T_M_PSI="apps waited for memory %s%% of the last minute"
T_M_MGLRU="apps kept in memory"
T_M_MGLRU_AGGR="apps kept in memory (aggressive)"
T_N_RX="rx budget %s"
T_N_RAMP="ramp (other links)"
T_N_QUEUE="queue (other links)"
T_N_UNSUP="%s: %s requested · NOT SUPPORTED by this kernel"
T_N_FAILED="%s: %s requested · NOT APPLIED"
T_N_PENDING="%s: %s · waiting for a link"
T_N_RUNNING="%s: %s requested · running %s"
T_N_MOBILE="mobile"
T_N_SUF_UNSUP="%s NOT SUPPORTED"
T_N_SUF_FAIL="%s NOT APPLIED"
T_N_SUF_WAIT="%s waits for the link"
T_N_BUF_ON="buffers: %s · %s on the default route"
T_N_BUF_OFF="buffers: %s · not on the route yet (pending or replaced)"
T_N_REGION_FAIL="Wi-Fi region: %s · NOT APPLIED"
T_N_SCAN0="Wi-Fi scan: background scanning off (networks found only when you look)"
T_N_SCAN1="Wi-Fi scan: every 10 min"
T_N_SCAN2="Wi-Fi scan: every 5 min (framework default)"
T_N_SCAN3="Wi-Fi scan: every 2 min"
T_N_SCAN4="Wi-Fi scan: unthrottled (roams sooner, costs battery)"
T_N_SCAN5="Wi-Fi scan: every 30 min (battery rung; slower network discovery)"
T_N_RADIO_ON="cellular/radio controls: enabled by explicit choice"
T_N_RADIO_OFF="cellular/radio controls: off · profiles leave Android radio policy untouched"
T_N_LEAVE_WEAK="leave Wi-Fi: on a weak signal (below %s dBm)"
T_N_LEAVE_UNUSABLE="leave Wi-Fi: weak signal or no working internet"
T_N_LEAVE_AGGR="leave Wi-Fi: weak, broken or slow - hands over to mobile at once"
T_N_HO_FAST="Wi-Fi → mobile handover: fast (cellular context kept ready while awake)"
T_N_HO_STORED="Wi-Fi → mobile handover: mobile data is not kept ready (radio controls off) - leaving still works, mobile data takes a few seconds"
T_N_FB_ACTIVE="Wi-Fi leave watch: %s"
T_N_FB_WAIT="Wi-Fi leave watch: waiting - Wi-Fi is not carrying the default route (mobile data, or no Wi-Fi)"
T_N_FB_WATCH="Wi-Fi leave watch: watching · signal %s dBm, leaves below %s dBm"
T_N_FB_UNVAL="Wi-Fi leave watch: Wi-Fi without internet detected · signal %s dBm"
T_N_FB_COOL="Wi-Fi leave watch: pause after the last switch, %s min left"
T_N_FB_REL="Wi-Fi leave watch: Wi-Fi released, %s min left"
T_N_FB_OFF="Wi-Fi leave watch: off"
T_N_FB_STORED="Wi-Fi fallback: stored, inactive (radio controls off)"
T_N_LTE_STOP="LTE while screen off: on · stopped itself - %s"
T_N_LTE_PARKED="LTE while screen off: on · 5G parked right now"
T_N_LTE_TIMER="LTE while screen off: on · timer running (90 s after screen off)"
T_N_LTE_ALLOWED="LTE while screen off: on · 5G allowed (screen is on)"
T_N_LTE_LIGHT_LTE="5G only when needed: on · LTE now (light traffic), 5G returns on a heavy download"
T_N_LTE_LIGHT_5G="5G only when needed: on · 5G in use, watching the traffic"
T_N_LTE_LIGHT_IDLE="5G only when needed: on · the traffic watcher is not running - it starts at the next screen-on"
T_N_LTE_LIGHT_NONR="5G only when needed: on · no 5G on this SIM or here - nothing to switch, the watcher rests (it looks again after a week or when 5G is allowed)"
T_N_LTE_LIGHT_HINT="5G only when needed: off · on mobile data, light traffic (music, feeds) costs less over LTE - WebUI → Mobile Network"
T_N_LTE_NO5G="LTE while screen off: on · 5G is NOT allowed right now - if you did not turn it off, turn it on in the SIM settings"
T_N_ROUTE="route via %s"
T_N_ROUTE_RX="%s MB rx"
T_N_MTU="TCP MTU recovery"
T_N_RPS_LITTLE="network load on the efficiency cores"
T_N_RPS_ALL="network load on all cores"
T_N_TXQ_SHORT="short transmit queue"
T_N_TXQ_SHORTER="shortest transmit queue"
T_L_FAST="modem LPM: fast · data call held up (low latency)"
T_L_SAVE="modem LPM: save · radio idling, keepalives stretched"
T_L_NIGHT="modem LPM: night · screen off, radio relaxed"
T_L_NORMAL_HO="modem LPM: normal · handover active, radio left alone"
T_L_NORMAL="modem LPM: normal · profile defaults"
T_W_REGION="region: %s"
T_W_FORCED=" (forced)"
T_W_SIM="SIM says %s"
T_W_REGION_FORCED="region: forced%s (radio off?)"
T_W_TXQ="txqueue %s"
T_W_LINK="link %s"
T_W_PS_SCR="power save: on while the screen is off"
T_W_PS_ALWAYS="power save: always on"
T_W_PS_NA="Wi-Fi power save: set, but this ROM has no iw tool to apply it"
T_G_ON="A-GPS on"
T_G_OFF="A-GPS off"
T_G_XTRA="XTRA servers set"
T_BS_HEAD="BOOT SAFETY"
T_BS_1="ASB removed its display properties after two failed boots."
T_BS_2="Re-enable blur and animations one at a time to find the culprit."
T_BS_CNT="(boot-safety counter at %s/2 - last boot did not report completion)"
T_I_BLUR_OFF="blur: off"
T_I_BLUR_STOCK="blur: stock"
T_I_ANIM_SIMPLE="animations: simplified"
T_I_ANIM_NORMAL="animations: normal"
T_I_ANIM_SIMPLE_AUTO="animations: simplified (auto, follows blur)"
T_I_ANIM_NORMAL_AUTO="animations: normal (auto, follows blur)"
T_I_UISPEED="UI speed: managed (animations and touch windows scaled per profile)"
T_I_LOCK="lock screen: camera and wallet shortcuts hidden"
T_I_VIDHZ="Video refresh: lowered %s times, %s min at the lower rate"
T_I_ANIM_SCALE="animation scale: %sx (your setting)"
T_S_LEARNING="deep sleep: night mode, still learning your schedule"
T_S_NIGHT="deep sleep: night mode · %s (learned from %s nights)"
T_S_AOD="always-on display: paused for the night window"
T_S_MOD="deep sleep: moderate (idle after 5 min instead of 30)"
T_S_AGGR="deep sleep: aggressive (idle after 2 min; messages may lag)"
T_S_STOCK="deep sleep: stock"
T_S_NQ="night quiet: sensor polling slowed inside the sleep window"
T_S_WL_ACT="ASB acts on wakelocks"
T_S_FIT_LIMIT="fitness apps limited"
T_S_GMS_LITE="Google services trimmed (lite)"
T_S_GMS_STRICT="Google services trimmed (strict)"
T_S_GMSF_SAFE="Google telemetry frozen"
T_S_GMSF_MORE="Google telemetry and ad profiling frozen"
T_S_GMSF_MAX="Google components frozen (max)"
T_S_GNSS="background GPS trimmed"
T_S_DOZE_WL="Doze exemptions trimmed"
T_S_NIGHT_MODEM="quiet radio at night"
T_S_WL_APP="keeps the CPU awake: %s · %s min since unplug (%s)"
T_S_NIGHT_WIN="sleep window learned: %s–%s · %s nights"
T_WLV_RESTRICTED="restricted by ASB"
T_WLV_PROTECTED="protected - your call in Settings"
T_WLV_MUTED="notifications are off, yet it wakes the phone"
T_WLV_INUSE="in use - left alone"
T_WLV_REPORT="report only"
T_WLV_LIMITED="wakelocks limited by your fitness setting"
T_WLV_LIMIT_IGNORED="limit set, but this Android ignores it - the app still holds the CPU (turn it off in the app itself, or Battery -> Restricted)"
T_S_MC="Wi-Fi multicast held %s min since unplug - the Wi-Fi radio cannot doze (now: %s)"
T_S_MC_PAST="Wi-Fi multicast held %s min since unplug - Wi-Fi is off now; current radio cost is not shown, and past cost cannot be inferred from held time alone"
T_S_MC_NONE="nobody"
T_S_VPN="VPN is on (%s) and the mobile data path (rmnet/IPA) is what keeps the phone awake most: the tunnel's keepalives wake the modem and CPU all night. ASB cannot change that - the VPN app's keepalive / always-on settings, split tunnelling or Wi-Fi at night can"
T_Y_BG_RELAX="background processes: unlimited (phantom monitor off)"
T_Y_BG_STRICT="background processes: Android default (32 max)"
T_Y_OEM="OEM toggles: managed (RAM expansion, battery, heat)"
T_Y_VIB_STOCK="vibration: stock (not managed)"
T_Y_VIB_OFF="vibration: off"
T_Y_VIB="vibration: %s/10"
T_Y_VIB_LIVE="live %s"
T_Y_TOUCH_FOLLOW="touch: follows"
T_Y_TOUCH_OFF="touch: off"
T_Y_TOUCH="touch: %s/10"
T_Y_MODULES="enabled modules:"
T_Y_OVL_MNT="overlay: %s mount(s)"
T_Y_OVL_LIVE="overlay: live (private namespace)"
T_Y_OVL_PART="overlay: partial -%s not visible to the system"
T_Y_OVL_NONE="overlay: not detected"
T_Y_KERNEL="kernel %s"
T_Y_IO="I/O scheduler: mode %s · live %s · stock baseline %s"
T_Y_IO_ADIOS="ADIOS: exposed by the kernel; ASB Auto may select it (no battery/throughput gain assumed)"
T_Y_IO_NOADIOS="ADIOS: not exposed by this kernel; the usual discovered scheduler policy is unchanged"
T_Y_UP="up %sh %sm"
T_Y_ATHENA="Athena killer off"
T_Y_LOG_STOCK="device logging untouched"
T_Y_LOG_MIN="logging minimal"
T_Y_LOG_V="log detail %s"
T_Y_LSP="LSPosed verbose log off"
T_Y_MMFEED="multimedia telemetry off"
T_Y_SCHEDSTATS="scheduler accounting off"
T_Y_LTPO="LTPO: ASB has priority"
T_AB="switched here automatically · returns to %s when charged"
T_BAD_HEAD="NOT APPLIED"
T_ALL_OK="All configured tweaks verified applied"
# CHECKED ON THE DEVICE: per WebUI category, enabled vs actually working
T_LC_HEAD="CHECKED ON THE DEVICE · %s of %s working"
T_LC_WAIT_N="%s after reboot"
T_LC_LINK_N="%s waiting for a connection"
T_LC_NOSUP_N="%s not supported"
T_LC_NOSUP="Not supported on this device: %s"
T_LC_IDLE="Nothing enabled to check: %s"
T_LC_OFF="%s: enabled in WebUI, not active on the device"
T_LC_DRIFT="%s: should be %s, device has %s"
T_LC_REFUSED="%s: refused by the system (%s)"
T_LC_G_IFACE="Interface"
T_LC_G_FEEL="Display & Haptics"
T_LC_G_NET="Network"
T_LC_G_CAMERA="Camera"
T_LC_G_AUDIO="Audio"
T_LC_G_BATTERY="Battery"
T_LC_G_KERNEL="Kernel"
T_LC_G_ZYGISK="Zygisk"
T_LC_G_UI="System"
T_PARAMS_HEAD="PARAMETERS"
T_P_FEATURES="Feature groups on: %s of %s"
T_P_KNOBS="Settings and kernel knobs: %s checked, %s working"
T_P_KNOBS_ABSENT="%s not on this device"
T_P_KNOBS_REFUSED="%s refused by the system"
T_P_KNOBS_HELD="%s held back by a guard or waiting"
T_P_KNOBS_NONE="Settings and kernel knobs: no read-back record yet (written at the first apply after boot)"
T_P_PROPS="System properties: %s set, %s left as they are"
T_P_PROPS_NOPACK="System properties: not changed - this firmware has no certified device pack (safe default)"
T_P_PROPS_OFF="System properties: not applied (%s)"
T_P_FILES="Config files in the overlay: %s, live on the system: %s"
T_P_FILES_BLOCKED="Config files in the overlay: %s, held by the boot guard"
T_P_FILES_REST="%s of them not live right now"
T_ALL_REFUSED="Applied except %s Android setting(s): %s - not in effect; this is not an install failure (details: asbdiag)"
T_B_GOV="governor is not running"
T_B_UHQA="hi-fi profile — persist.audio.uhqa is not 1 (restart audioserver?)"
T_B_LOUD="loudness %s — volume table not reshaped (reboot needed?)"
T_B_DSP_LIB="DSP +%s dB — libz_asbdsp.so not installed (reinstall)"
T_B_DSP_BIND="DSP +%s dB — effect registered but the odm bind is not mounted"
T_B_DSP_FUSE="  (overlay is blocked by the bootloop fuse — see uninstall/reinstall)"
T_B_DSP_REG="DSP +%s dB — effect not registered by install (reinstall)"
T_B_DSP_EN="DSP +%s dB — persist.asb.dsp.enable is not 1"
T_B_DSP_AF="DSP +%s dB — effect not registered in AudioFlinger, nothing is processed (attacher %s)"
T_B_BLUR_PROP="blur — set in system.prop (persist.sys.sf.disable_blurs), applies after a reboot"
T_B_BLUR_UNSET="blur — persist.sys.sf.disable_blurs not set (%s/%s legacy keys also off)"
T_B_WIFI="Wi-Fi %s — driver is on %s (override did not take)"
T_B_CAM="camera — retouch app list not injected (%s apps; %s)"
T_B_NOCFG="no live config"
# Plain unit words, not printf formats (a literal % here is fine).
U_PCTH="%/h"
U_H="h"

# One translation file per language, loaded over the defaults above. A missing key in
# a translation simply keeps the English line instead of printing an empty one.
case "$(printf '%s' "$_asb_loc" | tr '[:upper:]' '[:lower:]')" in
  *ru-*|*ru_*|ru) _asb_lang=ru ;;
  *uk-*|*uk_*|uk) _asb_lang=uk ;;
  *de-*|*de_*|de) _asb_lang=de ;;
  *es-*|*es_*|es) _asb_lang=es ;;
  *pt-*|*pt_*|pt) _asb_lang=pt ;;
  *tr-*|*tr_*|tr) _asb_lang=tr ;;
  *in-*|*id-*|*id_*|id|in) _asb_lang=id ;;
  *fr-*|*fr_*|fr) _asb_lang=fr ;;
  *hy-*|*hy_*|hy) _asb_lang=hy ;;
  *it-*|*it_*|it) _asb_lang=it ;;
  *ar-*|*ar_*|ar) _asb_lang=ar ;;
  zh-cn*|zh_cn*|*zh-hans*|zh) _asb_lang=zh ;;
  *) _asb_lang=en ;;
esac
# Plan S5: the Action button can run one chosen task instead of the report.
T_AB_REAPPLY="Applying the profile again: %s"
T_AB_SYSUI="Restarting the system interface (status bar and navigation)"
T_AB_CAMSTOCK="Camera grading set to stock for 90 s; it comes back by itself"
T_AB_DIAG="Collecting the diagnostic report, this takes a minute"
T_AB_DIAG_DONE="Report saved: %s"
T_AB_DONE="Done"
T_AB_FAILED="Did not finish: %s"
T_AB_HINT="The Action button is set in ASB: System, Action button. Report shows the full report again."
[ "$_asb_lang" != "en" ] && [ -r "$MODDIR/runtime/i18n/action_${_asb_lang}.sh" ] \
  && . "$MODDIR/runtime/i18n/action_${_asb_lang}.sh"
_ab_mode="$(sed -n 's/^[[:space:]]*action_button[[:space:]]*=[[:space:]]*\([a-z]*\).*/\1/p' "$MODDIR/config/governor.conf" 2>/dev/null | head -n 1)"
case "$_ab_mode" in
  reapply)
    _ab_p="$(cat "$MODDIR/current_profile" 2>/dev/null)"
    [ -n "$_ab_p" ] || _ab_p=balanced
    printf "$T_AB_REAPPLY\n" "$_ab_p"
    if sh "$MODDIR/apply_profile.sh" "$_ab_p" >/dev/null 2>&1; then echo "$T_AB_DONE"; else printf "$T_AB_FAILED\n" apply_profile; fi
    echo; echo "$T_AB_HINT"; exit 0 ;;
  sysui)
    echo "$T_AB_SYSUI"
    _ab_pid="$(pidof com.android.systemui 2>/dev/null)"
    if [ -n "$_ab_pid" ] && kill $_ab_pid 2>/dev/null; then echo "$T_AB_DONE"; else printf "$T_AB_FAILED\n" systemui; fi
    echo; echo "$T_AB_HINT"; exit 0 ;;
  camstock)
    echo "$T_AB_CAMSTOCK"
    _ab_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_camera_tools.sh" peek start 90 2>/dev/null | tail -n 1)"
    case "$_ab_out" in *state=active*) echo "$T_AB_DONE" ;; *) _ab_r="${_ab_out##*state=}"; printf "$T_AB_FAILED\n" "${_ab_r:-camera_tools}" ;; esac
    echo; echo "$T_AB_HINT"; exit 0 ;;
  diag)
    echo "$T_AB_DIAG"
    if sh "$MODDIR/system/bin/asbdiag" >/dev/null 2>&1 && [ -s /sdcard/ASB/logs/asb_diag_report.txt ]; then
      printf "$T_AB_DIAG_DONE\n" /sdcard/ASB/logs/asb_diag_report.txt
    else printf "$T_AB_FAILED\n" asbdiag; fi
    echo; echo "$T_AB_HINT"; exit 0 ;;
esac

# printf with a translated format. _s returns the text (for _join), _f prints a line.
_s() { _sfmt="$1"; shift; printf "$_sfmt" "$@"; }
_f() { _sfmt="$1"; shift; printf "$_sfmt\n" "$@"; }
# Append "$2" to the accumulator "$1", inserting the separator only between real items.
_join() {
  [ -n "$2" ] || { printf '%s' "$1"; return; }
  if [ -n "$1" ]; then printf '%s  ·  %s' "$1" "$2"; else printf '%s' "$2"; fi
}

PROFILE="$(cat "$MODDIR/current_profile" 2>/dev/null || echo balanced)"

_lvl=$(dumpsys battery 2>/dev/null | grep -m1 ' level:' | awk '{print $2}')
_btemp=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)
_cap_uah=$(cat /sys/class/power_supply/battery/charge_full 2>/dev/null)

_cputemp=0
for z in /sys/class/thermal/thermal_zone*/; do
  tp=$(cat "${z}type" 2>/dev/null)
  case "$tp" in
    cpu-1-1-0|cpu0-silver-usr|cpuss-2-usr|cpu-0-0-0)
      tv=$(cat "${z}temp" 2>/dev/null)
      [ -n "$tv" ] && [ "$tv" -gt 1000 ] 2>/dev/null && _cputemp=$((tv / 1000)) && break
      ;;
  esac
done
if [ "$_cputemp" -eq 0 ]; then
  for z in /sys/class/thermal/thermal_zone*/; do
    tp=$(cat "${z}type" 2>/dev/null)
    case "$tp" in
      *cpu*)
        tv=$(cat "${z}temp" 2>/dev/null)
        if [ -n "$tv" ] && [ "$tv" -gt 1000 ] 2>/dev/null; then
          dc=$((tv / 1000))
          [ "$dc" -gt "$_cputemp" ] && _cputemp=$dc
        fi
        ;;
    esac
  done
fi

if [ -n "$_btemp" ] && [ "$_btemp" -gt 0 ] 2>/dev/null; then
  _btempC=$((_btemp / 10))
  _btempCx=$((_btemp % 10))
else
  _btempC=0
  _btempCx=0
fi

# One forecast for every screen: the governor's (forecast_rate_x10 / forecast_basis), the
# same pair the WebUI reads; the older chain only when the governor publishes none.
_frx=$(grep -m1 "^forecast_rate_x10=" /dev/.asb/state 2>/dev/null | cut -d= -f2)
_frb=$(grep -m1 "^forecast_basis=" /dev/.asb/state 2>/dev/null | cut -d= -f2)
case "$_frx" in ''|*[!0-9]*) _frx=0 ;; esac
_eta_gov=0
_ewma_x10=0
_eta_kind=measured
if [ "$_frx" -gt 0 ] 2>/dev/null && { [ "$_frb" = now ] || [ "$_frb" = recent ] || [ "$_frb" = slot ]; }; then
  _ewma_x10=$_frx
  _eta_gov=1
  case "$_frb" in now) _eta_kind=measured ;; slot) _eta_kind=slot ;; *) _eta_kind=average ;; esac
else
  _ewma_x10=$(grep "^smart_drain_pctph_x10=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2)
  case "$_ewma_x10" in ''|*[!0-9]*) _ewma_x10=0 ;; esac
  _dwin=$(grep "^smart_drain_window_s=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2)
  case "$_dwin" in ''|*[!0-9]*) _dwin=0 ;; esac
  [ "$_dwin" -lt 600 ] 2>/dev/null && _ewma_x10=0
  if [ "$_ewma_x10" -le 0 ] 2>/dev/null; then
    _ewma_x10=$(grep "^smart_drain_ewma_x10=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2)
    case "$_ewma_x10" in ''|*[!0-9]*) _ewma_x10=0 ;; esac
    _eta_kind=average
  fi
  _sconf=$(grep "^smart_confidence=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2)
  case "$_sconf" in ''|*[!0-9]*) _sconf=0 ;; esac
  if [ "$_ewma_x10" -le 0 ] 2>/dev/null && [ "$_sconf" -ge 350 ]; then
    _ewma_x10=$(grep "^smart_bucket_drain_x10=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2)
    case "$_ewma_x10" in ''|*[!0-9]*) _ewma_x10=0 ;; esac
    _eta_kind=slot
  fi
fi
_now_x10=0; _now_min=0
if [ "$_eta_gov" = 1 ] && [ "$_frb" = now ]; then
  _now_x10=$_frx
  _now_min=$(grep -m1 "^smart_drain_window_s=" /dev/.asb/state 2>/dev/null | cut -d= -f2)
  case "$_now_min" in ''|*[!0-9]*) _now_min=0 ;; esac
  _now_min=$(( _now_min / 60 ))
fi
_dmf=/dev/.asb_drain_meter; [ -s "$_dmf" ] || _dmf=/data/adb/asb/drain_meter
_dmr="$(awk -v p="$PROFILE" '$1 == p && $2 >= 600 && $3 > 0 { printf "%d %d\n", int($3 * 360 / $2 + 0.5), int($2 / 60) }' "$_dmf" 2>/dev/null | head -1)"
case "$_dmr" in
  [1-9]*' '[0-9]*) _ewma_x10="${_dmr%% *}"; _dm_min="${_dmr##* }"; _eta_kind=meter ;;
esac
_on_ma=0
_eta_rate=0
if [ "$_ewma_x10" -gt 0 ] 2>/dev/null; then
  _eta_rate=$_ewma_x10
  _rate_txt="$((_ewma_x10 / 10)).$((_ewma_x10 % 10))${U_PCTH}"
  case "$_eta_kind" in
    measured) _eta_note="$(_s "$T_ETA_MEASURED" "$_rate_txt")" ;;
    slot)     _eta_note="$(_s "$T_ETA_SLOT" "$_rate_txt")" ;;
    meter)    _eta_note="$(_s "$T_ETA_METER" "$_rate_txt" "$_dm_min")" ;;
    *)        _eta_note="$(_s "$T_ETA_AVG" "$_rate_txt")" ;;
  esac
  if [ -n "$_cap_uah" ] && [ "$_cap_uah" -gt 0 ] 2>/dev/null; then
    _on_ma=$(( (_cap_uah / 1000) * _ewma_x10 / 1000 ))
  else
    _on_ma=500
  fi
fi
if [ "$_on_ma" -lt 50 ] 2>/dev/null; then
  case "$PROFILE" in
    performance) _on_ma=650 ;;
    battery)     _on_ma=400 ;;
    *)           _on_ma=500 ;;
  esac
  _eta_note="$T_ETA_HEUR"
  _eta_rate=0
fi
_off_ma=$(( _on_ma / 10 ))
[ "$_off_ma" -lt 40 ] && _off_ma=40
[ "$_off_ma" -gt 90 ] && _off_ma=90

_remain_mah=0
if [ -n "$_cap_uah" ] && [ "$_cap_uah" -gt 0 ] 2>/dev/null && [ -n "$_lvl" ]; then
  _remain_mah=$(( (_cap_uah / 1000) * _lvl / 100 ))
fi

_ton_h=0
_ton_m=0
_toff_h=0
_toff_m=0
if [ "$_eta_rate" -gt 0 ] 2>/dev/null && [ -n "$_lvl" ] && [ "$_lvl" -gt 0 ] 2>/dev/null; then
  _ton_min=$(( _lvl * 600 / _eta_rate ))
  _ton_h=$(( _ton_min / 60 ))
  _ton_m=$(( _ton_min % 60 ))
elif [ "$_remain_mah" -gt 0 ] 2>/dev/null && [ "$_on_ma" -gt 0 ] 2>/dev/null; then
  _ton_min=$(( _remain_mah * 60 / _on_ma ))
  _ton_h=$(( _ton_min / 60 ))
  _ton_m=$(( _ton_min % 60 ))
fi
# Idle half: the governor's MEASURED screen-off drain when it has one (offdrain, %/h x100,
# learned from real screen-off windows of an hour or more). The tenth-of-screen-on guess
# above stays only as the fallback - it sat at its 40 mA floor on a phone measured at ~37.
_offx="$(grep -m1 '^offdrain_pctph_x100=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_offx" in ''|*[!0-9]*) _offx=0 ;; esac
_offn="$(grep -m1 '^offdrain_windows=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_offn" in ''|*[!0-9]*) _offn=0 ;; esac
# fix196: the WebUI cards show the CURRENT profile's own measured figure (fix189); this page
# printed the phone-wide one, and on a phone that has both the two disagreed - 0.63 %/h here
# against 0.42 %/h on the Smart card in the same minute. Prefer the active profile's figure
# with its own window count; the phone-wide one stays the fallback for a profile with no
# clean screen-off window yet.
if [ -n "$PROFILE" ]; then
  # fix253: use exactly the WebUI's basis - latest complete meter window, then its aggregate,
  # then the governor's per-profile average. A fresh night must not be 0.40 %/h on Monitor and
  # an older 1.28 %/h here. Zero-step windows contribute their conservative upper bound.
  _dmf=/dev/.asb_drain_meter; [ -s "$_dmf" ] || _dmf=/data/adb/asb/drain_meter
  _poff="$(awk -v p="$PROFILE" '$1 == p && $6 > 0 {
      if ($8 >= 3600) { r = $7 > 0 ? $7 : int((360000 + $8 - 1) / $8); print r, $6; exit }
      if ($4 > 0) { r = $5 > 0 ? int($5 * 3600 / $4 + 0.5) : int((360000 + $4 - 1) / $4); print r, $6; exit }
    }' "$_dmf" 2>/dev/null | head -1)"
  case "$_poff" in
    [1-9]*' '[1-9]*) _offx="${_poff%% *}"; _offn="${_poff##* }" ;;
    *)
      _poff="$(grep -m1 '^offdrain_by_profile=' /dev/.asb/state 2>/dev/null | cut -d= -f2 \
        | tr ',' '\n' | awk -F: -v p="$PROFILE" '$1 == p && $2 > 0 && $3 > 0 { print $2, $3; exit }')"
      case "$_poff" in
        [1-9]*' '[1-9]*) _offx="${_poff%% *}"; _offn="${_poff##* }" ;;
      esac
      ;;
  esac
fi
_idle_measured=0
if [ "$_offx" -gt 0 ] 2>/dev/null && [ -n "$_lvl" ] && [ "$_lvl" -gt 0 ] 2>/dev/null; then
  _toff_min=$(( _lvl * 6000 / _offx ))
  _toff_h=$(( _toff_min / 60 )); _toff_m=$(( _toff_min % 60 )); _idle_measured=1
elif [ "$_remain_mah" -gt 0 ] 2>/dev/null && [ "$_off_ma" -gt 0 ] 2>/dev/null; then
  _toff_min=$(( _remain_mah * 60 / _off_ma ))
  _toff_h=$(( _toff_min / 60 ))
  _toff_m=$(( _toff_min % 60 ))
fi

_auto_bat=$(grep -oE '"auto_bat":[01]' /dev/.asb/state 2>/dev/null | head -1 | cut -d: -f2)
_qn_active=$(grep -oE '"qn_active":[01]' /dev/.asb/state 2>/dev/null | head -1 | cut -d: -f2)

_rec_count=0
_rec_disabled=0
_rec_reason=""
if [ -r /dev/.asb/recovery.json ]; then
  _rec_line=$(cat /dev/.asb/recovery.json 2>/dev/null)
  _rec_count=$(echo "$_rec_line" | sed -n 's/.*"recovery_count":\([0-9]*\).*/\1/p')
  _rec_disabled=$(echo "$_rec_line" | sed -n 's/.*"gov_disabled":\([0-9]*\).*/\1/p')
  _rec_reason=$(echo "$_rec_line" | sed -n 's/.*"last_recovery_reason":"\([^"]*\)".*/\1/p')
  case "$_rec_count" in ''|*[!0-9]*) _rec_count=0 ;; esac
  case "$_rec_disabled" in ''|*[!0-9]*) _rec_disabled=0 ;; esac
fi

# Smart Mode status
_smart_enabled=0
_smart_bucket=0
_smart_daypart=0
_smart_we=0
_smart_conf=0
_smart_alpha=500
_smart_fb=4
_smart_app=0
_smart_sleep=0
_smart_veto=0
if [ -r /data/adb/asb/smart_mode_enabled ]; then
  _smart_enabled=$(cat /data/adb/asb/smart_mode_enabled 2>/dev/null)
  case "$_smart_enabled" in ''|*[!0-9]*) _smart_enabled=0 ;; esac
fi
if [ "$_smart_enabled" = "1" ] && [ -r /dev/.asb/state ]; then
  _smart_bucket=$(grep -m1 '^smart_bucket_id=' /dev/.asb/state | cut -d= -f2)
  _smart_daypart=$(grep -m1 '^smart_daypart=' /dev/.asb/state | cut -d= -f2)
  _smart_we=$(grep -m1 '^smart_is_weekend=' /dev/.asb/state | cut -d= -f2)
  _smart_conf=$(grep -m1 '^smart_confidence=' /dev/.asb/state | cut -d= -f2)
  _smart_alpha=$(grep -m1 '^smart_alpha_battery=' /dev/.asb/state | cut -d= -f2)
  _smart_fb=$(grep -m1 '^smart_fallback_level=' /dev/.asb/state | cut -d= -f2)
  _smart_app=$(grep -m1 '^smart_app_hint=' /dev/.asb/state | cut -d= -f2)
  _smart_sleep=$(grep -m1 '^smart_sleep_override=' /dev/.asb/state | cut -d= -f2)
  _smart_veto=$(grep -m1 '^smart_thermal_veto=' /dev/.asb/state | cut -d= -f2)
  for _v in _smart_bucket _smart_daypart _smart_we _smart_conf _smart_alpha _smart_fb _smart_app _smart_sleep _smart_veto; do
    eval _val="\$$_v"
    case "$_val" in ''|*[!0-9]*) eval "$_v=0" ;; esac
  done
fi
# The same daypart words as the learning block below: the header used its own set
# ("evening") while the block said "afternoon" for the same slot.
_daypart_name=""
case "$_smart_daypart" in
  0) _daypart_name="$M_DP0" ;;
  1) _daypart_name="$M_DP1" ;;
  2) _daypart_name="$M_DP2" ;;
  3) _daypart_name="$M_DP3" ;;
  4) _daypart_name="$M_DP4" ;;
  5) _daypart_name="$M_DP5" ;;
esac
[ "$_smart_we" = "1" ] && _we_name="$M_WEEKEND" || _we_name="$M_WEEKDAY"

# Everything below is rendered in a PROPORTIONAL font dialog, not a terminal.
# Box frames and space-padded columns cannot line up there (an emoji is two cells wide but one
# character), which is why the old ╭──╮ frame came out ragged.
echo ""
# The version from module.prop, not a literal: the header said "V65" on every build, so a
# screenshot could not tell a tester's debug3 from a release.
_mver="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -1)"
echo "  🚀  AutoSystemBoost ${_mver:-V67}"
if [ "$_smart_enabled" = "1" ]; then
  _conf_pct=$((_smart_conf / 10))
  # 1-based, the same numbering the "WHAT SMART HAS LEARNED" block uses ("7 of 12") - the
  # header said "bucket 6" for the same slot a few lines above it.
  _f "  🤖  $T_SMART_HDR" "$((_smart_bucket + 1))" "$_daypart_name" "$_we_name" "$_conf_pct"
  # The profile still matters under Smart: it is the rail the learner moves within, so
  # "Smart" alone does not tell you what the caps are anchored to.
  _f "  🎛  $T_PROFILE_SMART" "$PROFILE"
elif [ "$PROFILE" = "stock" ]; then
  _f "  🎛  $T_PROFILE_STOCK" "$PROFILE"
else
  _f "  🎛  $T_PROFILE_MANUAL" "$PROFILE"
fi

# Smart V8 stage 5: the goal slider (smart_goal, -100..100) replaced the manual lean; its autonomy
# half is the same tilt (100 = 60 %). A config from before still carries smart_battery_bias - the
# governor reads it as the goal, and so does this screen.
_goal="$(grep -E '^[[:space:]]*smart_goal=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
_bias="$(grep -E '^[[:space:]]*smart_battery_bias=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
case "$_goal" in ''|0|-*|*[!0-9-]*) : ;; *) _bias=$((_goal * 6)) ;; esac
case "$_bias" in ''|*[!0-9]*) _bias="" ;; esac
# Show the LIVE learning weight, the same number the WebUI shows as "battery-lean", so the two
# screens agree.
# The goal's tilt is a different thing - it is the user's configured tilt, not the current
# runtime weight - so it was showing 60% while the WebUI showed the live 100%, and they looked
# like a bug.
_alpha_live="$(grep -m1 '^smart_alpha_battery=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
# One line for both: the live weight and the tilt the user set are related numbers, and three
# separate lines (lean, tilt, and a "Battery bias" repeat further down) read as three settings.
if [ "$PROFILE" = "stock" ]; then
  :
elif [ -n "$_alpha_live" ]; then
  _bl_line="  ⚖️  $(_s "$T_LEAN_NOW" "$((_alpha_live / 10))")"
  [ -n "$_bias" ] && [ "$_bias" != "0" ] && _bl_line="${_bl_line}$(_s "$T_LEAN_TILT" "$((_bias / 10))")"
  printf '%s\n' "$_bl_line"
elif [ -n "$_bias" ] && [ "$_bias" != "0" ]; then
  _f "  ⚖️  $T_TILT_ONLY" "$((_bias / 10))"
fi
# The throttling threshold is now user-settable, so it belongs where the profile is - reading a
# temperature elsewhere in the report and not knowing what it is compared against was the gap.
#
# They used to sit further down, after the throttling line already called _cfg - so
# the action screen printed "_cfg: not found" right under the battery tilt and the
# throttling temperature came out blank. A helper has to exist before its first use.
_cfg() {
  grep -E "^[[:space:]]*$1=" "$MODDIR/config/governor.conf" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r'
}
_feat() {
  grep -E "^$1=" "$MODDIR/features.conf" 2>/dev/null | tail -1 | sed 's/.*=//' | tr -d ' \r'
}

_ste="$(_cfg sustained_temp_enter)"
[ "$PROFILE" != "stock" ] && [ -n "$_ste" ] && [ "$_ste" != "65" ] && _f "  🌡️  $T_THROTTLE_TEMP" "$_ste"
if [ "$_rec_disabled" = "1" ]; then
  _f "  ⚠️  $T_SAFE_MODE" "${_rec_reason:-recovery}"
elif [ "$_rec_count" -gt 0 ] 2>/dev/null; then
  _f "  ⚠️  $T_RECOVERY" "$_rec_count" "${_rec_reason:-unknown}"
fi
_cfgrc="$(grep -m1 '^cfg_load_rc=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_cfgrc" in ''|0) : ;; *) _f "  ⚠️  $T_CFG_REFUSED" "$_cfgrc" ;; esac

# PARAMETERS (V66): how much ASB set on this phone and how much of it actually holds, from the
# module's own records - nothing here is estimated.
#  - feature groups: features.conf, the switches every runtime writer is gated on;
#  - settings and kernel knobs: the apply ledger (runtime/asb_apply_ledger.sh), each key's
#    LATEST read-back result, with the same retired-key exclusions as the verdict at the end;
#  - system properties: the managed-property applier's own state file;
#  - overlay files: each config file in the module compared with what init's mount namespace
#    (/proc/1/root) serves at that path - equal content means the patched copy is live.
echo ""
echo "  📊  ${T_PARAMS_HEAD}"
_pf_on=0; _pf_all=0
while IFS= read -r _pf_l; do
  case "$_pf_l" in [A-Z]*=*) ;; *) continue ;; esac
  _pf_k="${_pf_l%%=*}"
  case "$_pf_k" in *[!A-Z0-9_]*) continue ;; esac
  _pf_v="${_pf_l#*=}"; _pf_v="${_pf_v%%#*}"; _pf_v="$(printf '%s' "$_pf_v" | tr -d ' \t\r')"
  _pf_all=$((_pf_all + 1))
  [ "$_pf_v" = 1 ] && _pf_on=$((_pf_on + 1))
done < "$MODDIR/features.conf" 2>/dev/null
[ "$_pf_all" -gt 0 ] && _f "       $T_P_FEATURES" "$_pf_on" "$_pf_all"

_pk="$(awk -F'|' '$2 != "reconcile" && $2 != "trial" && NF >= 7 {
    if ($2 == "settings" && ($3 == "network_recommendations_enabled" ||
        $3 == "cloud_dns_happy_eyeballs_priority_enabled" ||
        $3 == "assisted_gps_enabled" || $3 ~ /^gps_xtra_server(_[12])?$/ ||
        $3 ~ /^ntp_server(_[234])?$/)) next
    last[$2 "/" $3] = $7
  }
  END {
    for (k in last) {
      n++; r = last[k]
      if (r == "applied" || r == "already_set") ok++
      else if (r == "unsupported") ab++
      else if (r == "not_writable" || r == "readback_mismatch") rf++
      else hd++
    }
    printf "%d %d %d %d %d\n", n, ok, ab, rf, hd
  }' /data/adb/asb/apply_ledger 2>/dev/null)"
read -r _pk_n _pk_ok _pk_ab _pk_rf _pk_hd <<EOF_PK
${_pk:-0 0 0 0 0}
EOF_PK
if [ "${_pk_n:-0}" -gt 0 ] 2>/dev/null; then
  _f "       $T_P_KNOBS" "$_pk_n" "$_pk_ok"
  _pk_rest=""
  [ "${_pk_ab:-0}" -gt 0 ] && _pk_rest="$(_join "$_pk_rest" "$(_s "$T_P_KNOBS_ABSENT" "$_pk_ab")")"
  [ "${_pk_rf:-0}" -gt 0 ] && _pk_rest="$(_join "$_pk_rest" "$(_s "$T_P_KNOBS_REFUSED" "$_pk_rf")")"
  [ "${_pk_hd:-0}" -gt 0 ] && _pk_rest="$(_join "$_pk_rest" "$(_s "$T_P_KNOBS_HELD" "$_pk_hd")")"
  [ -n "$_pk_rest" ] && echo "         ${_pk_rest}"
else
  echo "       ${T_P_KNOBS_NONE}"
fi

_pp=/data/adb/asb/managed_props.state
if [ -r "$_pp" ]; then
  _pp_st="$(sed -n 's/^status=//p' "$_pp" | head -1)"
  _pp_rs="$(sed -n 's/^reason=//p' "$_pp" | head -1)"
  if [ "$_pp_st" = applied ]; then
    _f "       $T_P_PROPS" "$(sed -n 's/^applied=//p' "$_pp" | head -1)" "$(sed -n 's/^skipped=//p' "$_pp" | head -1)"
  else
    case "$_pp_rs" in
      unvalidated_fingerprint_or_properties_domain) echo "       ${T_P_PROPS_NOPACK}" ;;
      *) _f "       $T_P_PROPS_OFF" "${_pp_rs:-${_pp_st:-unknown}}" ;;
    esac
  fi
fi

_po_root=""
[ -r /proc/1/root/system ] && _po_root=/proc/1/root
_po_n=0; _po_live=0
for _po_d in "$MODDIR/system/vendor" "$MODDIR/system/product" "$MODDIR/system/system_ext" "$MODDIR/system/etc"; do
  [ -d "$_po_d" ] || continue
  for _po_f in $(find "$_po_d" -type f 2>/dev/null | head -400); do
    _po_n=$((_po_n + 1))
    cmp -s "$_po_f" "${_po_root}/system${_po_f#"$MODDIR/system"}" 2>/dev/null && _po_live=$((_po_live + 1))
  done
done
if [ "$_po_n" -gt 0 ]; then
  if [ -f /data/adb/asb/vendor_overlay_blocked ]; then
    _f "       $T_P_FILES_BLOCKED" "$_po_n"
  else
    _f "       $T_P_FILES" "$_po_n" "$_po_live"
    [ "$_po_live" -lt "$_po_n" ] && _f "         $T_P_FILES_REST" "$((_po_n - _po_live))"
  fi
fi
unset _pf_on _pf_all _pf_l _pf_k _pf_v _pk _pk_n _pk_ok _pk_ab _pk_rf _pk_hd _pk_rest _pp _pp_st _pp_rs _po_root _po_n _po_live _po_d _po_f
echo ""
_cpu_note=""
[ "${_cputemp:-0}" -ge 80 ] 2>/dev/null && _cpu_note="  $T_HOT"
if [ "$_btempC" -gt 0 ]; then
  printf '%s%s\n' "  🌡  $(_s "$T_CPU_BATT" "$_cputemp" "${_btempC}.${_btempCx}")" "$_cpu_note"
else
  printf '%s%s\n' "  🌡  $(_s "$T_CPU_ONLY" "$_cputemp")" "$_cpu_note"
fi
# Charging state next to the level: "100%" alone does not say whether the phone is on the
# charger, and the time-to-empty below means nothing while it is.
_bstat="$(cat /sys/class/power_supply/battery/status 2>/dev/null)"
# "Not charging" with a charger online is battery protection holding the level (fix148):
# on the cable, so no time-to-empty either.
if [ "$_bstat" = "Not charging" ]; then
  for _bsp in usb ac dc wireless wls pc_port; do
    [ "$(cat /sys/class/power_supply/$_bsp/online 2>/dev/null)" = 1 ] && { _bstat=Held; break; }
  done
fi
case "$_bstat" in
  Charging) _bst_l="  ·  $T_CHARGING" ;;
  Full)     _bst_l="  ·  $T_FULL" ;;
  Held)     _bst_l="  ·  $T_HELD" ;;
  *)        _bst_l="" ;;
esac
echo "  🔋  ${_lvl:-?}%${_bst_l}"
[ "$_auto_bat" = "1" ] && _f "  🔻 $T_AUTO_BAT_ACTIVE"
[ "$_qn_active" = "1" ] && _f "  🌙 $T_NQ_ACTIVE"

if [ "$_smart_enabled" = "1" ]; then
  _alpha_pct=$((_smart_alpha / 10))
  # bucket/daypart/confidence are already on the header line - only print the things
  # that are NOT always true, so the screen stays short and every line carries news.
  if [ "$_smart_fb" != "0" ]; then
    _fb_name=""
    case "$_smart_fb" in
      1) _fb_name="$T_FB1" ;;
      2) _fb_name="$T_FB2" ;;
      3) _fb_name="$T_FB3" ;;
      4) _fb_name="$T_FB4" ;;
    esac
    _f "  ↩️  $T_LEARNING_FB" "$_fb_name"
  fi
  [ "$_smart_sleep" = "1" ] && _f "  🌙  $T_NIGHT_SAFE"
  [ "$_smart_veto" = "1" ] && _f "  🔥  $T_VETO_ACTIVE"
fi
echo ""
case "$_bstat" in
  Charging|Full|Held)
    _f "  ⏳  $T_ETA_CHG" ;;
  *)
    _f "  ⏳  $T_ETA" "$_eta_note"
    # Same 72 h ceiling as the WebUI: past three days the idle figure is arithmetic, not a
    # forecast, and the two screens should never disagree about it.
    if [ "$(( _toff_h * 60 + _toff_m ))" -gt 4320 ] 2>/dev/null; then
      _f "       $T_ETA_LINE_CAP" "$_ton_h" "$_ton_m"
    else
      _f "       $T_ETA_LINE" "$_ton_h" "$_ton_m" "$_toff_h" "$_toff_m"
    fi
    if [ "$_eta_kind" = meter ] && [ "$_now_x10" -gt 0 ] 2>/dev/null && [ "$_now_min" -gt 0 ] 2>/dev/null; then
      _f "       $T_ETA_NOW" "$((_now_x10 / 10)).$((_now_x10 % 10))" "$_now_min"
    fi
    if [ "$_idle_measured" = 1 ]; then
      # How many windows stand behind the figure: one night is a point, not a rate.
      # _offn was read with _offx above and follows its scope (the profile's own count when
      # the per-profile figure won).
      case "$_offn" in ''|*[!0-9]*) _offn="" ;; esac
      printf '       %s%s\n' "$(_s "$T_ETA_IDLE_MEAS" "$((_offx / 100)).$(printf '%02d' $((_offx % 100)))")" \
        "${_offn:+$(_s "$T_ETA_IDLE_N" "$_offn")}"
    fi ;;
esac
# The gauge's own scale, measured by the governor from screen-on discharge (current vs the
# falling SOC). Shown only when it is clearly not 1: on the OnePlus 15 it is about 0.5, so
# any milliamp figure on this screen or in a log reads half of what the battery delivers.
# Direct reads: _st is defined further down, and calling it here printed "_st: not found"
# twice into the report (field action log, fix44).
_csx="$(grep -m1 '^current_scale_x100=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_csn="$(grep -m1 '^current_scale_windows=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_csx$_csn" in *[!0-9-]*|'') _csx=-1 ;; esac
if [ "${_csx:--1}" -gt 0 ] 2>/dev/null && [ "${_csn:-0}" -ge 2 ] 2>/dev/null \
   && { [ "$_csx" -lt 80 ] || [ "$_csx" -gt 125 ]; }; then
  if [ "$_csx" -lt 80 ]; then
    _csm=$(( (10000 / _csx + 5) / 10 ))
    _f "       $T_CUR_SCALE_LOW" "$((_csm / 10)).$((_csm % 10))" "$_csn"
  else
    _f "       $T_CUR_SCALE" "$((_csx / 100)).$(printf '%02d' $((_csx % 100)))" "$_csn"
  fi
fi

# ── Live state ──────────────────────────────────────────────────────────────────
# Read from the config the daemon reads, not from whatever the WebUI last drew.

_a_prof="$(_cfg audio_profile)";  [ -n "$_a_prof" ] || _a_prof="stock"
_a_dac="$(_cfg audio_dac_hifi)"
_a_loud="$(_cfg media_loudness)"; [ -n "$_a_loud" ] || _a_loud="stock"
_a_dsp="$(_cfg dsp_loudness)";    [ -n "$_a_dsp" ]  || _a_dsp="off"
# 0 is "off" too - the shipped value. Treating it as a gain printed "DSP +0 dB" and then
# three NOT APPLIED lines telling a user with the DSP switched off to reinstall.
case "$_a_dsp" in 0|false) _a_dsp="off" ;; esac
_a_dsp_outoff=0
if [ "$(_cfg dsp_outputs)" = "off" ] && [ "$_a_dsp" != "off" ]; then _a_dsp="off"; _a_dsp_outoff=1; fi
_a_bt="$(_cfg bt_absvol_mode)";   [ -n "$_a_bt" ]   || _a_bt="stock"
_c_lvl="$(_cfg CAMERA_LEVEL)";    [ -n "$_c_lvl" ]  || _c_lvl="0"
_blur="$(_cfg disable_blur)"
_cool="$(_cfg cool_gaming)"
_dsp_so=0
{ [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || [ -f /vendor/lib/soundfx/libz_asbdsp.so ]; } && _dsp_so=1
# Assigned inside the WIFI / CAMERA gates further down; seed them here so the
# verification block at the end cannot read them unset.
_cc_drv=""
_vb_n=0

# Every place an effects config can live on any of these devices, in one list so the AUDIO
# section and the NOT APPLIED check below can never disagree about where to look.
# Both names matter: the SKU dirs on SM8650 carry audio_effects.xml, NOT
# audio_effects_config.xml - the installer registered into exactly those two files and the
# checker, which globbed only the *_config name under sku_*, reported the effect as missing on
# a device where it was live.
_asb_effect_files() {
  for _d in /odm/etc /vendor/etc /vendor/odm/etc /system/etc \
            /vendor/etc/audio/sku_* /odm/etc/audio/sku_* \
            /vendor/etc/audio /odm/etc/audio /system/vendor/etc/audio; do
    for _n in audio_effects_config.xml audio_effects.xml; do
      [ -f "$_d/$_n" ] && echo "$_d/$_n"
    done
  done
}

_st() { grep -m1 "^$1=" /dev/.asb/state 2>/dev/null | cut -d= -f2; }

_g_state="$(_st state)"
_g_owner="$(_st cap_owner)"
_g_cpumax="$(_st cpu_max)"
_g_dwell="$(_st dwell_sec)"
_g_iq="$(_st iq)"
_g_thermal="$(_st thermal)"
# The Monitor's "Headroom" figure (fix186): the most limited cluster's live ceiling against
# its hardware maximum. headroom_pct is the msm_performance read-back of one cluster - it
# printed "thermal headroom 75%" beside the Monitor's 40% for the same moment.
_g_head="$(_st headroom_real_pct)"
case "$_g_head" in ''|-*) _g_head="$(_st headroom_pct)" ;; esac
if [ -n "$_g_state" ]; then
  echo ""
  echo "  ⚡  ${H_GOV}"
  # cap_owner is empty until the governor has taken ownership; saying "unknown" is
  # noise, so just omit it and let the state speak.
  # Words, not enum names: "LIGHT_IDLE · caps by vendor" was the governor's vocabulary,
  # not the reader's.
  case "$_g_state" in
    DEEP_IDLE)  _gsn="$T_GS_DEEP" ;;
    LIGHT_IDLE) _gsn="$T_GS_LIGHT" ;;
    MODERATE)   _gsn="$T_GS_MOD" ;;
    HEAVY)      _gsn="$T_GS_HEAVY" ;;
    SUSTAINED)  _gsn="$T_GS_SUST" ;;
    GAMING)     _gsn="$T_GS_GAME" ;;
    *)          _gsn="$_g_state" ;;
  esac
  # "for 0s" read as a glitch on a state that had just been entered (debug6 report).
  case "$_g_dwell" in ''|*[!0-9]*) _g_dwell="" ;; *) [ "$_g_dwell" -lt 5 ] && _g_dwell="" ;; esac
  if [ -n "$_g_dwell" ]; then _f "       $T_STATE_FOR" "$_gsn" "$_g_dwell"
  else _f "       $T_STATE" "$_gsn"; fi
  case "$_g_owner" in
    ''|unknown|none) : ;;
    vendor) _f "       $T_CEIL_VENDOR" ;;
    shell)  _f "       $T_CEIL_SHELL" ;;
    *)      _f "       $T_CEIL_ASB" ;;
  esac

  # The prime is the cluster that decides both heat and responsiveness - say where it sits
  # and what put it there, using the step the writer really sends.
  _cpr="$(_st cap_prime_reason)"; _cpe="$(_st cap_prime_eff_khz)"; _cprq="$(_st requested_cpu_max_prime)"
  _sp_top=""
  for _spx in $(_st slot_policy_ids | tr ',' ' '); do
    [ "$_spx" -ge 0 ] 2>/dev/null && _sp_top="$_spx"
  done
  if [ -n "$_cpr" ] && [ "${_cpe:-0}" -gt 0 ] 2>/dev/null; then
    _cpe_s="$_cpe"
    if [ -n "$_sp_top" ]; then
      for _sf in $(cat "/sys/devices/system/cpu/cpufreq/policy${_sp_top}/scaling_available_frequencies" 2>/dev/null); do
        [ "$_sf" -le "$_cpe" ] 2>/dev/null && [ "$_sf" -gt "${_cpe_b:-0}" ] 2>/dev/null && _cpe_b="$_sf"
      done
      [ -n "$_cpe_b" ] && _cpe_s="$_cpe_b"
    fi
    case "$_cpr" in
      profile)             _cpr_t="$T_CPR_PROFILE" ;;
      efficiency_envelope) _cpr_t="$T_CPR_ENV" ;;
      thermal_budget:*)    _cpr_t="$(_s "$T_CPR_HEAT" "${_cpr#thermal_budget:}")" ;;
      *)                   _cpr_t="$_cpr" ;;
    esac
    if [ "${_cprq:-0}" -gt "$_cpe_s" ] 2>/dev/null && [ "$(_st prime_escape)" != 1 ] && [ "$(_st unlock_lift)" != 1 ]; then
      _cpr_hw="$(cat "/sys/devices/system/cpu/cpufreq/policy${_sp_top}/cpuinfo_max_freq" 2>/dev/null)"
      if [ -n "$_sp_top" ] && [ "${_cpr_hw:-0}" -gt 0 ] 2>/dev/null && [ $(( _cprq * 2 )) -gt "$_cpr_hw" ]; then
        _cpr_t="$(_s "$T_CPR_TAIL" "$((_cpe_s / 1000))")"
      else
        _cpr_t="$(_s "$T_CPR_FLOOR" "$((_cpe_s / 1000))")"
      fi
      _cpe_s="$_cprq"
    fi
    _f "       $T_PRIME_CEIL" "$((_cpe_s / 1000))" "$_cpr_t"
  fi
  _pec="$(_st prime_escape_count)"
  if [ "$(_st prime_escape)" = "1" ]; then
    _f "       $T_BURST_ON"
    [ "$(_st prime_escape_mid)" = "1" ] && _f "       $T_BURST_MID"
  elif [ "${_pec:-0}" -gt 0 ] 2>/dev/null; then
    _f "       $T_BURST_N" "$_pec"
  fi
  # Unlock lift (fix150): ceilings raised for a few seconds after each wake.
  _ull="$(_st unlock_lifts)"
  _uls="$(_cfg unlock_lift_s)"
  [ "${_ull:-0}" -gt 0 ] 2>/dev/null && _f "       $T_UNLOCK_N" "$_ull" "${_uls:-3}"
  _gx=""
  case "$PROFILE" in
    performance|stock) : ;;
    *)
      _ulp="$(_cfg unlock_lift_pct)"
      case "$_ulp" in ''|*[!0-9]*) _ulp=80 ;; esac
      [ "$_ulp" -lt 50 ] && _ulp=50
      [ "$_ulp" -gt 100 ] && _ulp=100
      if [ "$PROFILE" = battery ]; then
        _ulp=$((_ulp * 4 / 5))
        [ "$_ulp" -lt 50 ] && _ulp=50
      fi
      [ "${_uls:-3}" != 0 ] && _gx="$(_join "$_gx" "$(_s "$T_G_LIFT" "$_ulp")")" ;;
  esac
  _pcp="$(_cfg perf_ceiling_pct)"
  case "$_pcp" in ''|100|*[!0-9]*) : ;; *) _gx="$(_join "$_gx" "$(_s "$T_G_PERF_CEIL" "$_pcp")")" ;; esac
  [ "$(_cfg sustained_temp_mode)" = stock ] && _gx="$(_join "$_gx" "$T_G_THERM_ROM")"
  if [ "$(_cfg heavy_prime_escape)" = 0 ]; then
    _gx="$(_join "$_gx" "$T_G_NO_ESCAPE")"
  else
    _peb="$(_cfg prime_escape_burst_s)"; _per="$(_cfg prime_escape_rest_s)"
    case "${_peb:-20}:${_per:-40}" in
      20:40|*[!0-9:]*) : ;;
      *) _gx="$(_join "$_gx" "$(_s "$T_G_ESCAPE_T" "${_peb:-20}" "${_per:-40}")")" ;;
    esac
  fi
  [ "$PROFILE" = smart ] && [ "$(_cfg smart_media_guard)" = 1 ] && _gx="$(_join "$_gx" "$T_G_MEDIA_GUARD")"
  [ "$(_cfg charge_aware_enable)" = 0 ] && _gx="$(_join "$_gx" "$T_G_NO_CHARGE")"
  [ "$(_cfg auto_battery_enable)" = 0 ] && _gx="$(_join "$_gx" "$T_G_NO_AUTOBAT")"
  [ "$PROFILE" = battery ] && [ "$(_cfg bat_suppress_gaming)" = 0 ] && _gx="$(_join "$_gx" "$T_G_GAME_BAT")"
  [ "$(_st walt_window_owner)" = rom ] && _gx="$(_join "$_gx" "$T_G_WALT_ROM")"
  [ -n "$_gx" ] && _f "       $T_ALSO" "$_gx"

  _gl=""
  [ -n "$_g_head" ] && _gl="$(_join "$_gl" "$(_s "$T_HEADROOM" "$_g_head")")"
  case "$(_st thermal_source_confidence)" in
    2) _gl="$(_join "$_gl" "$T_SENS_OK")" ;;
    1) _gl="$(_join "$_gl" "$T_SENS_UNV")" ;;
  esac
  [ "${_g_thermal:-0}" != "0" ] && _gl="$(_join "$_gl" "$(_s "$T_THERMAL_N" "$_g_thermal")")"
  [ -n "$_gl" ] && echo "       ${_gl}"
  [ "$(_st thermal_cooldown)" = "1" ] && _f "       $T_COOLDOWN"
  # Whether a vendor-raised ceiling actually cost anything: raised vs really used.
  _vct="$(_st vendor_ceiling_ticks)"; _vcu="$(_st vendor_ceiling_used_ticks)"
  if [ "${_vct:-0}" -gt 0 ] 2>/dev/null; then
    if [ "${_vcu:-0}" -gt 0 ] 2>/dev/null; then _f "       $T_VC_USED" "$_vct" "$_vcu"
    else _f "       $T_VC_UNUSED" "$_vct"; fi
  fi
fi

# Show the SAME learner numbers the WebUI shows, so the two screens agree.
_l_sess="$(_st smart_sessions_total)"
[ -n "$_l_sess" ] || _l_sess="$(_st hist_sessions)"   # fall back on older governors
_l_conf="$(_st smart_last_confidence)"
[ -n "$_l_conf" ] || _l_conf="$(_st smart_confidence)"   # fall back on older governors
_l_pkg="$(_st smart_pkg)"
# smart_drain_pctph_x10 first: the EWMA field reads 0 on this governor (confirmed on
# device - pctph said 114 while ewma said 0), so preferring the EWMA meant the drain line
# never printed at all. Keep the EWMA as a fallback for older governors that fill it.
_l_drain="$(_st smart_drain_pctph_x10)"
# fix186: the rate of the session in progress, which the governor itself trusts only after
# ten minutes with the screen on (the forecast above says "estimate" until then). Printed as
# "drain now: 9.9 %/h" after six minutes it contradicted the forecast two lines higher; under
# ten minutes this line now says how far the measurement has got instead.
_l_dwin="$(_st smart_drain_window_s)"
_l_drain_wait=""
case "$_l_dwin" in
  ''|*[!0-9]*) case "$_l_drain" in ''|0) _l_drain="$(_st smart_drain_ewma_x10)" ;; esac ;;   # older governors
  *) if [ "$_l_dwin" -lt 600 ]; then _l_drain_wait=$((_l_dwin / 60)); _l_drain=""; fi ;;
esac
# Not gated on Smart being active.
#
# smart_mode_enabled goes to 0 when the profile leaves Smart, and that took the whole LEARNING
# block with it - so a user who dropped to 20% and got auto-switched to Battery saw "unknown, 0
# sessions" on a governor that had ten sessions banked and knew it.
# The sessions are history, not a live feature: they do not stop existing because the current
# profile is not Smart, and they are what Smart will use again next time it runs.
if [ -n "${_l_sess}${_l_pkg}" ]; then
  echo ""
  echo "  🧠  ${H_LEARN}"
  _ll=""
  if [ -n "$_l_sess" ]; then
    _ll="${_l_sess} $(_npl "$_l_sess" M_SES_LEARNED)"
  fi
  # Confidence tier, worded the same way the WebUI tiers it.
  if [ -n "$_l_conf" ] && [ "$_l_conf" -gt 0 ] 2>/dev/null; then
    if   [ "$_l_conf" -ge 650 ]; then _tier="$T_TIER_STRONG"
    elif [ "$_l_conf" -ge 350 ]; then _tier="$T_TIER_ACTIVE"
    else _tier="$T_TIER_LEARN"; fi
    _ll="$(_join "$_ll" "${_tier} $((_l_conf / 10))%")"
  fi
  # What the current bucket has learned, and therefore why Smart is leaning the way it
  # is. The alpha number alone told nobody anything.
  _bt="$(_st smart_bucket_temp_x10)"; _bd="$(_st smart_bucket_drain_x10)"
  if [ -n "$_bt" ] && [ "$_bt" -gt 0 ] 2>/dev/null; then
    # A literal degree sign: printf %b expands \n and friends but not \uXXXX, so the
    # escape came out as the four characters "u00b0" on screen.
    _bl="       ${M_THIS_HOUR}: $((_bt / 10)).$((_bt % 10))°C"
    [ -n "$_bd" ] && [ "$_bd" -gt 0 ] 2>/dev/null \
      && _bl="${_bl}  ·  $((_bd / 10)).$((_bd % 10))${U_PCTH}"
    printf '%b\n' "$_bl"
    # Compare against this device's learned thresholds, not fixed degrees.
    _tw="$(_st smart_therm_warm_x10)"; _tc="$(_st smart_therm_cool_x10)"
    case "$_tw" in ''|*[!0-9]*) _tw=420 ;; esac
    case "$_tc" in ''|*[!0-9]*) _tc=380 ;; esac
    [ "$_bt" -gt "$_tw" ] 2>/dev/null && echo "       (${M_WARM_HERE})"
    [ "$_bt" -lt "$_tc" ] 2>/dev/null && echo "       (${M_COOL_HERE})"
  fi
  [ "$_smart_enabled" != "1" ] && _ll="$(_join "$_ll" "$M_BANKED")"
  [ -n "$_ll" ] && echo "       ${_ll}"
  if [ -n "$_l_drain" ] && [ "$_l_drain" -gt 0 ] 2>/dev/null; then
    echo "       ${M_DRAIN_NOW}: $((_l_drain / 10)).$((_l_drain % 10))${U_PCTH}"
  elif [ -n "$_l_drain_wait" ] && [ "$(_st screen)" != 0 ]; then
    # shellcheck disable=SC2059
    echo "       ${M_DRAIN_NOW}: $(printf "${M_DRAIN_WAIT:-measuring - %s of 10 min with the screen on}" "$_l_drain_wait")"
  fi
  # test64 (owner log): Action runs from the root manager, so it is always "foreground" here.
  case "$_l_pkg" in ''|*magisk*|*ksu*|*kernelsu*|*apatch*|*sukisu*|*mmrl*) ;; *) echo "       ${M_FOREGROUND}: ${_l_pkg}" ;; esac

  # Full picture, only while Smart is the profile actually steering.
  #
  # Everything below already existed as a number in /dev/.asb/state and was readable by
  # nobody: 46 smart_* fields, of which the report showed four. The learner is the part of
  # this module people are most sceptical about, and "trust me, it is learning" is not an
  # answer - so this says what it has measured, what it concluded, and what it is doing
  # about it, in the order someone would ask.
  if [ "$_smart_enabled" = "1" ]; then
    echo ""
    echo "  🎓  ${H_SMART}"

    # --- 1. when it thinks it is -----------------------------------------------------
    _bid="$(_st smart_bucket_id)"; _dp="$(_st smart_daypart)"; _we="$(_st smart_is_weekend)"
    case "$_dp" in
      0) _dpn="$M_DP0" ;; 1) _dpn="$M_DP1" ;; 2) _dpn="$M_DP2" ;;
      3) _dpn="$M_DP3" ;; 4) _dpn="$M_DP4" ;; 5) _dpn="$M_DP5" ;;
      *) _dpn="?" ;;
    esac
    [ "$_we" = "1" ] && _dayk="$M_WEEKEND" || _dayk="$M_WEEKDAY"
    # Displayed 1-based. The internal id starts at 0, and "0 of 12" reads like a count
    # that has not started rather than the first of twelve.
    _bid_h=$(( ${_bid:-0} + 1 ))
    echo "       ${M_SLOT}: ${_dpn} · ${_dayk} (${_bid_h} ${M_SLOT_OF})"
    echo "         ${M_SLOT_H1}"
    echo "         ${M_SLOT_H2}"

    # --- 2. how sure it is -----------------------------------------------------------
    _conf="$(_st smart_confidence)"; _ses="$(_st smart_sessions_total)"
    if [ -n "$_conf" ] && [ "$_conf" -gt 0 ] 2>/dev/null; then
      echo "       ${M_CONF}: $((_conf / 10))%  ·  ${_ses:-0} $(_npl "${_ses:-0}" M_SES_BANK)"
      # These two were left in English inside an otherwise translated block - visible on a
      # Russian screenshot as one stray sentence among the rest.
      [ "$_conf" -lt 350 ] 2>/dev/null && echo "         ${M_CONF_LOW}"
      [ "$_conf" -ge 650 ] 2>/dev/null && echo "         ${M_CONF_HIGH}"
    fi

    # --- 3. what it measured ---------------------------------------------------------
    _bt2="$(_st smart_bucket_temp_x10)"; _bd2="$(_st smart_bucket_drain_x10)"
    _tw2="$(_st smart_therm_warm_x10)"; _tc2="$(_st smart_therm_cool_x10)"
    if [ -n "$_bt2" ] && [ "$_bt2" -gt 0 ] 2>/dev/null; then
      # Drain is only recorded from screen-on stretches of 10 minutes or more, so a bucket
      # a person only ever visits briefly - the night one, checking the time - learns a
      # temperature but never a drain rate. Printing "0.0%/h" there states a measurement
      # that was never taken, next to a temperature that was: the two numbers on that line
      # had different standing and looked identical.
      if [ "${_bd2:-0}" -gt 0 ] 2>/dev/null; then
        echo "       ${M_MEASURED}: $((_bt2 / 10)).$((_bt2 % 10))°C ${M_TYP_PEAK}, $((_bd2 / 10)).$((_bd2 % 10))${U_PCTH} ${M_DRAIN}"
      else
        echo "       ${M_MEASURED}: $((_bt2 / 10)).$((_bt2 % 10))°C ${M_TYP_PEAK} (${M_DRAIN_NOSAMPLE})"
      fi
      if [ -n "$_tw2" ] && [ "$_tw2" -gt 0 ] 2>/dev/null; then
        # Say the band, then the edges. "warm above 56, cool below 48" listed two
        # thresholds and read as a single self-contradicting range - the normal zone
        # between them was never stated, so the two numbers looked like nonsense.
        echo "       ${M_NORMAL}: $((_tc2 / 10))-$((_tw2 / 10))°C"
        echo "         ${M_ABOVE} $((_tw2 / 10))°C ${M_LEANS} $((_tc2 / 10))°C ${M_ALLOWS}"
        echo "         ${M_NOTFIXED1}"
        echo "         ${M_NOTFIXED2}"
      fi
    fi

    # --- 4. what it decided ----------------------------------------------------------
    _alpha="$(_st smart_alpha_battery)"; _ib="$(_st smart_interactive_bonus)"
    if [ -n "$_alpha" ] && [ "$_alpha" -gt 0 ] 2>/dev/null; then
      if   [ "$_alpha" -ge 650 ] 2>/dev/null; then _lean="$M_LEAN_BAT"
      elif [ "$_alpha" -le 350 ] 2>/dev/null; then _lean="$M_LEAN_PERF"
      else _lean="$M_LEAN_BAL"; fi
      echo "       ${M_RIGHTNOW}: ${_lean} (${_alpha}/1000)"
      [ -n "$_ib" ] && [ "$_ib" -gt 0 ] 2>/dev/null \
        && echo "         ${M_TOUCH_BOOST} (+${_ib})"
      # fix150: a night slot with the screen on takes the evening's lean.
      [ "$(_st smart_night_awake)" = "1" ] && _f "         $T_NIGHT_AWAKE"
    fi

    # --- 5. what it is watching in real time -----------------------------------------
    _wl=""
    _ah="$(_st smart_app_hint)"
    case "$_ah" in
      0) _ahn="$M_IDLE" ;; 1) _ahn="$M_LIGHT" ;; 2) _ahn="$M_NORMAL_USE" ;;
      3) _ahn="$M_HEAVY" ;; 4) _ahn="$M_GAMING" ;; *) _ahn="" ;;
    esac
    [ -n "$_ahn" ] && _wl="${M_APP}: ${_ahn}"
    _hot="$(_st smart_app_hot)"
    [ "$_hot" = "1" ] && _wl="$(_join "$_wl" "$M_W_HOT")"
    _veto="$(_st smart_thermal_veto)"
    [ "$_veto" = "1" ] && _wl="$(_join "$_wl" "$M_W_VETO")"
    _slp="$(_st smart_sleep_override)"
    [ "$_slp" = "1" ] && _wl="$(_join "$_wl" "$M_W_SLEEP")"
    _lowb="$(_st smart_lowbat_override)"
    [ "$_lowb" = "1" ] && _wl="$(_join "$_wl" "$M_W_LOWBAT")"
    _chg="$(_st smart_charge_assist)"
    [ "$_chg" = "1" ] && _wl="$(_join "$_wl" "$M_W_CHG")"
    [ -n "$_wl" ] && echo "       ${M_WATCHING}: ${_wl}"

    _aph="$(_st smart_appheat_n)"
    [ -n "$_aph" ] && [ "$_aph" -gt 0 ] 2>/dev/null \
      && echo "       ${M_REMEMBERS} ${_aph}${M_APPS:+ ${M_APPS}}"

    # --- 6. how long the battery is expected to last ---------------------------------
    _bp="$(_st smart_budget_pred_h_x10)"
    if [ "$_eta_gov" = 1 ] && [ "${_ton_min:-0}" -gt 0 ] 2>/dev/null; then
      echo "       ${M_PREDICT}: $(_s "$T_ETA_SCREEN" "$_ton_h" "$_ton_m") ${_eta_note}"
    elif [ -n "$_bp" ] && [ "$_bp" -gt 0 ] 2>/dev/null; then
      # The prediction divides by the SMOOTHED drain, not the live one - say so and show the
      # rate. It sat two lines under "drain now: 25.1%/h" labelled "at the current rate"
      # while dividing by 7.3%/h, which read as a contradiction on the same screen.
      _ew="$(_st smart_drain_ewma_x10)"
      # The budget falls back to the slot's learned drain when the EWMA is still 0
      # (smart_budget_src=1); print that rate too, or the 3.3 h stands with no basis shown.
      if [ "${_ew:-0}" -le 0 ] 2>/dev/null && [ "$(_st smart_budget_src)" = "1" ]; then
        _ew="$(_st smart_bucket_drain_x10)"
      fi
      if [ "${_ew:-0}" -gt 0 ] 2>/dev/null; then
        echo "       ${M_PREDICT}: $((_bp / 10)).$((_bp % 10)) ${U_H} ${M_AT_RATE} $((_ew / 10)).$((_ew % 10))${U_PCTH}"
      else
        echo "       ${M_PREDICT}: $((_bp / 10)).$((_bp % 10)) ${U_H}"
      fi
    fi

    # --- 7. honest limits ------------------------------------------------------------
    _fb="$(_st smart_fallback_level)"
    case "$_fb" in
      0) : ;;
      1) echo "       ${M_NOTE_PARTIAL}" ;;
      2) echo "       ${M_NOTE_NEIGHBOUR}" ;;
      3) echo "       ${M_NOTE_NODATA}" ;;
    esac
    _qf="$(_st smart_q_fail)"
    [ -n "$_qf" ] && [ "$_qf" -gt 0 ] 2>/dev/null \
      && echo "       ${_qf} $(_npl "$_qf" M_DISCARDED)"
  fi
fi

# test53 (owner): the sections below run in the order their data needs (audio first,
# system last) and are printed in the WebUI category order. Each one writes into its own
# buffer; without a writable temp directory they print straight away, in run order.
_ao="$(mktemp -d "${TMPDIR:-/data/local/tmp}/asb_action.XXXXXX" 2>/dev/null)" && [ -d "$_ao" ] || _ao=""
_ao_to() { if [ -n "$_ao" ]; then printf '%s/%s' "$_ao" "$1"; else printf '%s' /proc/self/fd/1; fi; }
[ -z "$_ao" ] || trap 'rm -rf "$_ao"' EXIT
{
echo ""
echo "  🎵  ${H_AUDIO}"
_audio_l="$(_s "$T_A_PROFILE" "$_a_prof")"
case "$_a_dac" in 1|on|aggressive) _audio_l="$(_join "$_audio_l" "$T_A_DAC (H)")" ;; 2) _audio_l="$(_join "$_audio_l" "$T_A_DAC (AB)")" ;; esac
printf '       %s\n' "$_audio_l"
# This is the negotiated Bluetooth transport, not the source file's codec or bit rate.
# A2DP state-machine dumps differ across Android versions; absent fields remain unknown.
_a_link="$(dumpsys bluetooth_manager 2>/dev/null | awk '
  /A2dpStateMachine for / { active = ($0 ~ /\(Active\)/); next }
  active && /mCodecConfig:/ {
    s=$0; name=""; rate=""; bits=""
    if (s ~ /codecName:[^,]+/) { name=s; sub(/.*codecName:[[:space:]]*/,"",name); sub(/,.*/,"",name) }
    if (s ~ /mSampleRate:[^(]*\([0-9]+\)/) { rate=s; sub(/.*mSampleRate:[^(]*\(/,"",rate); sub(/\).*/,"",rate) }
    if (s ~ /mBitsPerSample:[^(]*\([0-9]+\)/) { bits=s; sub(/.*mBitsPerSample:[^(]*\(/,"",bits); sub(/\).*/,"",bits) }
    if (name != "" && length(name) < 40 && name ~ /^[A-Za-z0-9 _+.-]+$/) {
      printf "%s",name; if (rate != "" && rate+0 >= 8000 && rate+0 <= 384000) printf " · %s Hz",rate
      if (bits == 16 || bits == 24 || bits == 32) printf " · %s-bit",bits; print ""
    }
    exit
  }')"
if [ -n "$_a_link" ]; then
  case "$_asb_loc" in ru|ru-*|ru_*) printf '       Bluetooth: %s (параметры соединения)\n' "$_a_link" ;;
    *) printf '       Bluetooth: %s (link format)\n' "$_a_link" ;; esac
fi
# AudioFlinger reports the output mixer/HAL, not the encoding of the source
# track. Only report an explicitly non-standby output when it is unambiguous.
_a_output="$(dumpsys -t 3 media.audio_flinger 2>/dev/null | awk '
  function flush() {
    if (output && !standby_known) uncertain=1
    if (output && active) {
      count++; found_rate=rate; found_format=format
    }
  }
  /Output thread / { flush(); output=1; active=0; standby_known=0; rate=0; format=""; next }
  /^[[:space:]]*(Input|Record) thread / { flush(); output=0; active=0; next }
  output && tolower($0) ~ /^[[:space:]]*standby:[[:space:]]*(no|false|0)([[:space:]]|$)/ { active=1; standby_known=1; next }
  output && tolower($0) ~ /^[[:space:]]*standby:[[:space:]]*(yes|true|1)([[:space:]]|$)/ { active=0; standby_known=1; next }
  output && /^[[:space:]]*Sample rate:[[:space:]]*[0-9]+[[:space:]]*Hz/ { rate=$3+0; next }
  output && /AUDIO_FORMAT_PCM_(16_BIT|24_BIT_PACKED|24_BIT|32_BIT|FLOAT)/ {
    if (match($0,/AUDIO_FORMAT_PCM_(16_BIT|24_BIT_PACKED|24_BIT|32_BIT|FLOAT)/)) {
      raw=substr($0,RSTART,RLENGTH)
      if (raw == "AUDIO_FORMAT_PCM_16_BIT") format="16-bit PCM"
      else if (raw == "AUDIO_FORMAT_PCM_24_BIT_PACKED" || raw == "AUDIO_FORMAT_PCM_24_BIT") format="24-bit PCM"
      else if (raw == "AUDIO_FORMAT_PCM_32_BIT") format="32-bit PCM"
      else if (raw == "AUDIO_FORMAT_PCM_FLOAT") format="32-bit float PCM"
    }
  }
  END { flush(); if (!uncertain && count == 1 && found_rate >= 8000 && found_rate <= 384000) { printf "%d Hz",found_rate; if (found_format != "") printf " · %s",found_format; print "" } }
')"
if [ -n "$_a_output" ]; then
  case "$_asb_loc" in ru|ru-*|ru_*) printf '       Аудиовыход: %s (не формат трека)\n' "$_a_output" ;;
    *) printf '       Audio output: %s (not source format)\n' "$_a_output" ;; esac
fi
_loud_l="$(_s "$T_A_LOUD" "$_a_loud")"
[ "$_a_dsp" != "off" ] && _loud_l="$(_join "$_loud_l" "$(_s "$T_A_DSPGAIN" "$_a_dsp")")"
printf '       %s\n' "$_loud_l"
[ "$_a_bt" = "disabled" ] && _f "       $T_A_BTVOL"
_abx=""
case "$(_cfg bt_a2dp_offload)" in
  on)  _abx="$(_join "$_abx" "$T_A_BT_OFF_ON")" ;;
  off) _abx="$(_join "$_abx" "$T_A_BT_OFF_OFF")" ;;
esac
[ "$(_cfg bt_link_stability)" = stable ] && _abx="$(_join "$_abx" "$T_A_BT_STABLE")"
[ -n "$_abx" ] && _f "       $T_A_BT" "$_abx"
[ "$_a_dsp_outoff" = "1" ] && _f "       $T_A_DSP_OUTOFF"
if [ "$(_cfg audio_remove_volume_limit)" = "1" ]; then
  _a_safe_prop="$(getprop audio.safemedia.bypass 2>/dev/null)"
  _a_safe_state="$(dumpsys audio 2>/dev/null | sed -n 's/^[[:space:]]*mSafeMediaVolumeState=//p' | head -1)"
  case "$_a_safe_state" in
    SAFE_MEDIA_VOLUME_ACTIVE) _f "       $T_A_LIMIT_ON" ;;
    SAFE_MEDIA_VOLUME_DISABLED|SAFE_MEDIA_VOLUME_INACTIVE) _f "       $T_A_LIMIT_OFF" ;;
    *) if [ "$_a_safe_prop" = true ]; then _f "       $T_A_LIMIT_PROP"; else _f "       $T_A_LIMIT_WAIT"; fi ;;
  esac
fi
_a_rs="$(_cfg audio_resampler)"
case "$_a_rs" in
  high|max)
    _a_rs_sb=140; [ "$_a_rs" = "max" ] && _a_rs_sb=179
    if [ "$(getprop ro.audio.resampler.psd.stopband 2>/dev/null)" = "$_a_rs_sb" ]; then
      _f "       $T_A_RS_OK" "$_a_rs"
    else
      _f "       $T_A_RS_WAIT" "$_a_rs"
    fi ;;
esac
_a_vs="$(_cfg media_vol_steps)"
case "$_a_vs" in ''|*[!0-9]*) _a_vs=stock ;; *) [ "$_a_vs" -ge 16 ] && [ "$_a_vs" -le 100 ] || _a_vs=stock ;; esac
case "$_a_vs" in
  stock) : ;;
  *)
    _a_vs_live="$(dumpsys audio 2>/dev/null | awk '/^[[:space:]]*- STREAM_MUSIC[: ]/{f=1;next} f&&/^[[:space:]]*- STREAM_/{exit} f&&$1=="Max:"{print $2; exit}')"
    # Owner 12.12 (Android 17): no Max in the audio dump made this say "after the next reboot"
    # on a rebooted phone; media_session gives the range, and an unreadable count says nothing.
    case "$_a_vs_live" in ''|*[!0-9]*) _a_vs_live="$(timeout 5 cmd media_session volume --stream 3 --get 2>/dev/null | sed -n 's/.*in range \[[0-9]*\.\.\([0-9][0-9]*\)\].*/\1/p' | head -n 1)" ;; esac
    # OxygenOS keeps ten fine steps per slider step: ten times the setting is the setting in force.
    [ "$_a_vs_live" = "$((_a_vs * 10))" ] && _a_vs_live="$_a_vs"
    if [ -z "$_a_vs_live" ]; then
      :
    elif [ "$_a_vs_live" = "$_a_vs" ]; then
      _f "       $T_A_VS_OK" "$_a_vs"
    elif [ -n "$_a_vs_live" ] && [ "$(getprop ro.config.media_vol_steps 2>/dev/null)" = "$_a_vs" ]; then
      _f "       $T_A_VS_IGN" "$_a_vs_live" "$_a_vs"
    else
      _f "       $T_A_VS_WAIT" "$_a_vs"
    fi ;;
esac
# The compressor only exists while the DSP is on - saying "compressor: on" next to a
# disabled DSP describes a setting, not the device.
if [ "$_a_dsp" != "off" ]; then
  case "$(_cfg dsp_compressor)" in
    off|0|false) _f "       $T_A_COMP_OFF" ;;
    *)           _f "       $T_A_COMP_ON" ;;
  esac
fi
_a_bass="$(_cfg dsp_bass)"
case "$_a_bass" in ''|off|0) : ;; *) _f "       $T_A_BASS" "$_a_bass" ;; esac
# DSP voice tone (dsp_voice 0-10): two wide bands that move together - the voice "body" at
# 350 Hz +0.5 dB per step, the harsh 3 kHz band -0.6 dB per step. It was the one DSP control
# the action screen never mentioned, so a level set in the WebUI was invisible here.
_a_voice="$(_cfg dsp_voice)"
# Part of the DSP chain: with the DSP off the level is a setting, not something running.
[ "$_a_dsp" = "off" ] && _a_voice=0
case "$_a_voice" in
  ''|off|0|*[!0-9]*) : ;;
  *)
    _vb=$((_a_voice * 5)); _vh=$((_a_voice * 6))
    _f "       $T_A_VOICE" "$_a_voice" "$((_vb / 10)).$((_vb % 10))" "$((_vh / 10)).$((_vh % 10))"
    ;;
esac
_a_width="$(_cfg dsp_width)"
[ "$_a_dsp" = "off" ] && _a_width=0
case "$_a_width" in
  ''|off|0|*[!0-9]*) : ;;
  *) _f "       $T_A_WIDTH" "$_a_width" "$((_a_width * 10))" ;;
esac
if [ "$_a_dsp" != "off" ]; then
  _ax=""
  _a_cl="$(_cfg dsp_clarity)"
  case "$_a_cl" in
    ''|0|*[!0-9]*) : ;;
    *) _clh=$((_a_cl * 5)); [ "$_clh" -gt 40 ] && _clh=40
       _ax="$(_join "$_ax" "$(_s "$T_A_CLARITY" "$((_clh / 10)).$((_clh % 10))")")" ;;
  esac
  case "$(_cfg dsp_rumble)" in
    35|50|70) _ax="$(_join "$_ax" "$(_s "$T_A_RUMBLE" "$(_cfg dsp_rumble)")")" ;;
  esac
  _a_hr="$(_cfg dsp_headroom)"
  case "$_a_hr" in 15|30|50|100) : ;; *) _a_hr=15 ;; esac
  _ax="$(_join "$_ax" "$(_s "$T_A_HEADROOM" "$((_a_hr / 100)).$(printf '%02d' $((_a_hr % 100)))")")"
  _f "       $T_A_DSPF" "$_ax"
fi
if [ "$_a_dsp" != "off" ]; then
  _l64="✗"; _l32="✗"
  [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] && _l64="✓"
  [ -f /vendor/lib/soundfx/libz_asbdsp.so ] && _l32="✓"
  # A phone with no 32-bit ABI has no 32-bit audio client to load it: "—", not a failure
  # mark. SM8850 builds ship 64-bit only, and the ✗ read as a broken install.
  [ "$_l32" = "✗" ] && [ -z "$(getprop ro.product.cpu.abilist32 2>/dev/null)" ] && _l32="—"
  _dsp_abi="?"
  if [ -f /vendor/lib64/soundfx/libz_asbdsp.so ]; then
    if grep -aq 'ASB createEffect' /vendor/lib64/soundfx/libz_asbdsp.so 2>/dev/null; then
      _dsp_abi="AIDL"
    elif grep -aq 'AELI\|ASB_DSP' /vendor/lib64/soundfx/libz_asbdsp.so 2>/dev/null; then
      _dsp_abi="legacy"
    fi
  fi
  _f "       $T_A_LIB" "$_l64" "$_l32" "$_dsp_abi"
  _dsp_registered=0
  for _ecs in $(_asb_effect_files); do
    if grep -q 'asb_loudness' "$_ecs" 2>/dev/null; then
      _dsp_registered=1
      _f "       $T_A_REG" "$_ecs"
      break
    fi
  done
  _dsp_attacher="✗"
  pgrep -f '/data/adb/asb/asb_dsp_attach' >/dev/null 2>&1 && _dsp_attacher="✓"
  _dsp_live_mb="$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"
  case "$_dsp_live_mb" in ''|*[!0-9]*) _dsp_live="?" ;; *) _dsp_live="$(( _dsp_live_mb / 100 ))" ;; esac
  _dsp_on="$(getprop persist.asb.dsp.enable 2>/dev/null)"
  [ "$_dsp_registered" = "1" ] && _dsp_reg_mark="✓" || _dsp_reg_mark="✗"
  _f "       $T_A_STATUS" "$_a_dsp" "$_dsp_live" "${_dsp_on:-0}" "$_dsp_attacher" "$_dsp_reg_mark"
  # Whether the sound playing NOW goes through it. dsp_outputs=bt with the speaker playing
  # is correct and silent, and without this line it looks exactly like a broken DSP.
  _dsp_out="$(getprop persist.asb.dsp.outputs 2>/dev/null)"
  _dsp_rt="$(getprop persist.asb.dsp.route 2>/dev/null)"
  _dsp_ra="$(getprop persist.asb.dsp.route_allowed 2>/dev/null)"
  # Decided here from the two values on screen, the way the attacher decides it. The
  # published route_allowed can lag the route (older service.sh only refreshed the
  # route), which printed "playing on bt -> not processed" with outputs=bt.
  if [ -n "$_dsp_rt" ] && [ -n "$_dsp_out" ]; then
    case "$_dsp_out" in
      all) _dsp_ra=1 ;;
      *) case "+$_dsp_out+" in *"+$_dsp_rt+"*) _dsp_ra=1 ;; *) _dsp_ra=0 ;; esac ;;
    esac
  fi
  if [ -n "$_dsp_rt" ]; then
    case "$_dsp_ra" in
      1)
        # V66 test35: "processed" only where the effect really sits on the output the music
        # plays on - Bluetooth at 192 kHz can open its own output and leave it on a silent mixer.
        _dsp_wh=""
        if [ "${_dsp_on:-0}" = "1" ] && [ "$_dsp_attacher" != "✗" ] && [ -r "$MODDIR/runtime/asb_dsp_live.sh" ]; then
          . "$MODDIR/runtime/asb_dsp_live.sh"
          _dsp_wh="$(asb_dsp_live_where "" "$_dsp_rt")"
          asb_dsp_live_held "$_dsp_wh" "$_dsp_rt" && T_A_ON_STRAND="$T_A_ON_STRAND_OS"
        fi
        _dsp_whv() { printf '%s\n' "$_dsp_wh" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
        # 06.12 field log: attacher ✗ with enable=1 still read "processed" - with no attach
        # daemon there is no effect, and where=none / where=idle fell into the default branch.
        [ "${_dsp_on:-0}" = "1" ] && [ "$_dsp_attacher" = "✗" ] && _dsp_wh="where=none"
        case "$_dsp_wh" in
          where=none*) _f "       $T_A_ON_NONE" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" ;;
          where=idle*) _f "       $T_A_ON_ROUTE" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" ;;
          where=stranded*) _f "       $T_A_ON_STRAND" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" "$(_dsp_whv eff)" "$(_dsp_whv play)" "$(_dsp_whv play_rate)" ;;
          where=offload*) _f "       $T_A_ON_OFFLOAD" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" "$(_dsp_whv play_rate)" ;;
          where=direct*) _f "       $T_A_ON_DIRECT" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" "$(_dsp_whv play_rate)" "$(_dsp_whv play_type)" ;;
          *) _f "       $T_A_ON_PROC" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" ;;
        esac
        ;;
      0) _f "       $T_A_ON_NOT" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" ;;
      *) _f "       $T_A_ON_ROUTE" "${_dsp_out:-$T_A_ALL}" "$_dsp_rt" ;;
    esac
  fi
  # fix135: the two ways the sound goes flat with everything above in order - the gain's
  # heat back-off (loudspeaker, battery-based) and AudioFlinger suspending the effect because
  # an app enabled one of its own on the same output.
  if [ "$(sed -n 's/^reason=//p' /dev/.asb/dsp_thermal 2>/dev/null)" = "hot_speaker" ]; then
    _dsp_hb="$(sed -n 's/^bat_dC=//p' /dev/.asb/dsp_thermal 2>/dev/null)"
    case "$_dsp_hb" in ''|*[!0-9]*) _dsp_hb="?" ;; *) _dsp_hb="$((_dsp_hb / 10))" ;; esac
    _f "       $T_A_HEAT" "$_dsp_hb"
  fi
  if [ "${_dsp_on:-0}" = "1" ] && [ -r "$MODDIR/runtime/asb_dsp_live.sh" ]; then
    . "$MODDIR/runtime/asb_dsp_live.sh"
    case "$(asb_dsp_live_state)" in *suspended=y*) _f "       $T_A_SUSP" ;; esac
  fi
  # DSP plan D1: the last three music starts from the latency journal - whether the effect was
  # already there, how long it took otherwise and how it got there.
  if [ -r "$MODDIR/runtime/asb_dsp_live.sh" ]; then
    . "$MODDIR/runtime/asb_dsp_live.sh"
    _dsp_lat="$(asb_dsp_latency_rows "" 3)"
    if [ -n "$_dsp_lat" ]; then
      _f "       $T_A_LAT_HEAD"
      printf '%s\n' "$_dsp_lat" | while read -r _lc _lr _lw _lp _ll _lx; do
        case "$_lp" in
          ready) _lo="$T_A_LAT_READY" ;;
          signal) _lo="$(_s "$T_A_LAT_SIG" "$_ll")" ;;
          android) _lo="$(_s "$T_A_LAT_MOVED" "$_ll")" ;;
          restart) _lo="$(_s "$T_A_LAT_RESTART" "$_ll")" ;;
          offload) _lo="$(_s "$T_A_LAT_OFFLOAD" "$_ll")" ;;
          direct) _lo="$T_A_LAT_DIRECT" ;;
          off) _lo="$T_A_LAT_OFF" ;;
          stopped) _lo="$T_A_LAT_STOP" ;;
          *) _lo="$(_s "$T_A_LAT_FAIL" "$_lx")" ;;
        esac
        _f "         $T_A_LAT_ROW" "$_lc" "$_lr" "$_lw" "$_lo"
      done
    fi
  fi
fi

} >>"$(_ao_to audio)"
{
echo ""
echo "  📷  ${H_CAMERA}"
# Self-heal before reporting: if a camera bind from the manifest is not what init's namespace
# reads, put it back now (one read-back per file when it already is). The report below then
# describes the state the camera will actually use, not a boot-time race we could fix.
if [ ! -f /data/adb/asb/vendor_overlay_blocked ] && [ -r "$MODDIR/runtime/asb_odm_rebind.sh" ] \
   && grep -q '/camera/' /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; then
  sh "$MODDIR/runtime/asb_odm_rebind.sh" apply camera >/dev/null 2>&1
fi
# Read camera files the way the camera HAL does: through init's mount namespace. The
# action script (like any su shell) can run in a namespace of its own, where a bind made
# in init's namespace after it was cloned never appears - a field action log said "grade NOT
# on the live file" while init's namespace held the bound, graded table.
_camg() {
  if command -v nsenter >/dev/null 2>&1 && nsenter -t 1 -m -- true 2>/dev/null; then
    nsenter -t 1 -m -- grep "$@"
  else
    grep "$@"
  fi
}
# OxygenOS variants may expose the effective retouch config under either /odm or /vendor/odm.
# Do not report a staged/secondary root as live merely because it is checked first: select the
# readable candidate with the largest app list and retain its path for an actionable verdict.
_vb_n=0; _vb_live=""
for _vb_try in /odm/etc/camera/config/video_beauty_default_config \
               /vendor/odm/etc/camera/config/video_beauty_default_config; do
  [ -r "$_vb_try" ] || continue
  _vb_try_n="$(_camg -c '"packageName"' "$_vb_try" 2>/dev/null)"
  case "$_vb_try_n" in ''|*[!0-9]*) _vb_try_n=0 ;; esac
  if [ "$_vb_try_n" -gt "$_vb_n" ] 2>/dev/null; then
    _vb_n="$_vb_try_n"; _vb_live="$_vb_try"
  fi
done
_cam_l="$(_s "$T_C_LEVEL" "$_c_lvl")"
[ "${_vb_n:-0}" -gt 0 ] 2>/dev/null && _cam_l="$(_join "$_cam_l" "$(_s "$T_C_APPS" "$_vb_n")")"
echo "       ${_cam_l}"
[ -n "$_vb_live" ] && _f "       $T_C_CFG" "$_vb_live"
_cam_ag="$(_cfg CAMERA_AGGRESSIVE)"
_cam_in="$(_cfg CAMERA_AGGRESSIVE_INJECT)"
_cam_l=""
[ "$_cam_ag" = "1" ] && _cam_l="$(_join "$_cam_l" "$T_C_AGGR")"
# Only with a grade: at level 0 nothing is injected, whatever the mode says.
if [ "${_c_lvl:-0}" -gt 0 ] 2>/dev/null; then
  case "$_cam_in" in
    ''|standard) : ;;
    *) _cam_l="$(_join "$_cam_l" "$(_s "$T_C_INJ" "$_cam_in")")" ;;
  esac
fi
[ -n "$_cam_l" ] && echo "       ${_cam_l}"
# The grade is a ratio applied to the device's own tuning file, so report what it
# multiplied rather than a bare level number - the level alone says nothing about what
# changed. Only lines that differ from stock are printed.
_c_grain="$(_cfg CAMERA_GRAIN)";    case "$_c_grain" in ''|3) _c_grain="" ;; esac
_c_contr="$(_cfg CAMERA_CONTRAST)"; case "$_c_contr" in ''|3) _c_contr="" ;; esac
_c_port="$(_cfg CAMERA_PORTRAIT)";  case "$_c_port"  in ''|0) _c_port=""  ;; esac
_c_low="$(_cfg CAMERA_LOWLIGHT)";   case "$_c_low"   in ''|0) _c_low=""   ;; esac
# Out of 10: the WebUI sliders run 0-10, and "/8" printed "10/8" for a maxed slider.
[ -n "$_c_grain" ] && _f "       $T_C_GRAIN" "$_c_grain"
[ -n "$_c_contr" ] && _f "       $T_C_CONTR" "$_c_contr"
[ -n "$_c_port" ]  && _f "       $T_C_PORT" "$_c_port"
# Camera hold belongs here, not under SYSTEM.
#
# It reports that the governor is holding interactive caps BECAUSE the camera pipeline is
# streaming - a camera fact that was printed three sections away from everything else about the
# camera.
# The block that printed it also carried a mangled `echo ""echo ""`, emitting a stray blank
# line, and it was gated on lpm_mode and the LPM category, which have nothing to do with the
# camera: on a device with LPM switched off, camera hold was never reported at all.
if [ "$(_st camera_hold)" = "1" ]; then
  _f "       $T_C_HOLD"
fi
[ "$(_cfg camera_hold_enable)" = 0 ] && _f "       $T_C_NOHOLD"
[ -n "$_c_low" ]   && _f "       $T_C_LOW" "$_c_low"
# Whether the grade actually landed on the live partition, which is the only claim
# worth making - the config saying 4 proved nothing until this was checked.
_c_live="/odm/etc/camera/conf_tuning_params.json"
if [ "${_c_lvl:-0}" -gt 0 ] 2>/dev/null && [ -r "$_c_live" ]; then
  _c_bw="$(_camg -m1 -o '"BlendWeight"[^]]*]' "$_c_live" 2>/dev/null | sed 's/.*\[//;s/\]//')"
  case "$_c_bw" in
    *0.35,*0.5,*0.7*) _f "       $T_C_NOTLIVE" ;;
    ?*)               _f "       $T_C_LIVE" "$_c_bw" ;;
  esac
fi


} >>"$(_ao_to camera)"
{
echo ""
echo "  💾  ${H_MEMORY}"
_bgl="$(_cfg BG_TRIM_LEVEL)"
_ml=""
# aggressive without the opt-in file is the smart variant (service.sh): idle-only demotion,
# six-hour re-check, screen-off trim, no package disabling. Say which one is in force.
_bgl_s="$_bgl"
[ "$_bgl" = aggressive ] && [ ! -f /data/adb/asb/allow_disruptive_bg_trim ] && _bgl_s="$_bgl $T_M_BG_ASSAFE"
[ -n "$_bgl" ] && _ml="$(_join "$_ml" "$(_s "$T_M_BG" "$_bgl_s")")"
_swp="$(cat /proc/sys/vm/swappiness 2>/dev/null)"
[ -n "$_swp" ] && _ml="$(_join "$_ml" "$(_s "$T_M_SWAP" "$_swp")")"
[ -n "$_ml" ] && echo "       ${_ml}"
_mfree="$(grep -m1 MemAvailable /proc/meminfo 2>/dev/null | awk '{print int($2/1024)}')"
_zram="$(awk '/SwapTotal/{t=$2} /SwapFree/{f=$2} END{if(t>0) print int((t-f)/1024)}' /proc/meminfo 2>/dev/null)"
_ml=""
[ -n "$_mfree" ] && _ml="$(_join "$_ml" "$(_s "$T_M_FREE" "$_mfree")")"
[ -n "$_zram" ] && _ml="$(_join "$_ml" "$(_s "$T_M_ZRAM" "$_zram")")"
# test64 (owner): how well zram packs and whether apps actually stall on memory, not only sizes.
_zr="$(awk 'NR == 1 && $2 > 0 { printf "%.1f", $1 / $2 }' /sys/block/zram0/mm_stat 2>/dev/null)"
[ -n "$_zram" ] && [ -n "$_zr" ] && _ml="$(_join "$_ml" "$(_s "$T_M_ZRATIO" "$_zr")")"
[ -n "$_ml" ] && echo "       ${_ml}"
_psi="$(awk '$1 == "some" { for (i = 2; i <= NF; i++) if ($i ~ /^avg60=[0-9.]+$/) { sub(/^avg60=/, "", $i); printf "%.1f", $i } }' /proc/pressure/memory 2>/dev/null)"
[ -n "$_psi" ] && _f "       $T_M_PSI" "$_psi"
case "$(_cfg mglru_hold)" in
  hold)       _f "       $T_M_MGLRU" ;;
  aggressive) _f "       $T_M_MGLRU_AGGR" ;;
esac

} >>"$(_ao_to memory)"
{
if [ "$(_feat NET)" = "1" ]; then
  echo ""
  echo "  🌐  ${H_NETWORK}"
  _nl=""
  _cc="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
  [ -n "$_cc" ] && _nl="$(_join "$_nl" "$_cc")"
  _qd="$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
  [ -n "$_qd" ] && _nl="$(_join "$_nl" "$_qd")"
  _nb="$(cat /proc/sys/net/core/netdev_budget 2>/dev/null)"
  [ -n "$_nb" ] && _nl="$(_join "$_nl" "$(_s "$T_N_RX" "$_nb")")"
  [ -n "$_nl" ] && echo "       TCP: ${_nl}"

# What the user ASKED for, alongside what the kernel is actually running.
#
# The lines above read the live sysctls - true, but not the whole story: a request the kernel
# refused looks identical to one that was never made.
_nv="/data/adb/asb/net_apply_result"
_nverd() { [ -f "$_nv" ] && grep -E "^$1=" "$_nv" 2>/dev/null | head -1 | sed 's/.*=//'; }
_nfmt() {
  _w="$(_cfg "$2")"
  case "$_w" in ''|auto) return 0 ;; esac
  _v="$(_nverd "$2")"
  case "$_v" in
    unavailable) _f "       $T_N_UNSUP" "$1" "$_w" ;;
    failed)      _f "       $T_N_FAILED" "$1" "$_w" ;;
    pending)     _f "       $T_N_PENDING" "$1" "$_w" ;;
    # Running as asked: the TCP line above already shows it, so say nothing. Only a
    # mismatch is news.
    *)           if [ -n "$3" ] && [ "$3" != "$_w" ]; then
                   _f "       $T_N_RUNNING" "$1" "$_w" "$3"
                 fi ;;
  esac
}
_nfmt "$T_N_RAMP" net_congestion "$_cc"
_nfmt "$T_N_QUEUE" net_qdisc "$_qd"

# Per-link overrides print only when set, so the section stays short on a default install
# and grows only for someone who has actually split Wi-Fi from mobile.
# One line per link instead of one per key: four lines for two links was the longest part
# of the section and said less than "Wi-Fi: cubic + fq_codel".
for _plk in wifi mobile; do
  _pcc="$(_cfg net_congestion_${_plk})"; _pqd="$(_cfg net_qdisc_${_plk})"
  case "$_pcc" in auto) _pcc="" ;; esac
  case "$_pqd" in auto) _pqd="" ;; esac
  [ -n "${_pcc}${_pqd}" ] || continue
  [ "$_plk" = "wifi" ] && _plabel="Wi-Fi" || _plabel="$T_N_MOBILE"
  _pll="       ${_plabel}: ${_pcc:-auto} + ${_pqd:-auto}"
  for _pk in net_congestion_${_plk} net_qdisc_${_plk}; do
    case "$(_nverd "$_pk")" in
      unavailable|unsupported) _pll="${_pll} · $(_s "$T_N_SUF_UNSUP" "${_pk#net_}")" ;;
      failed)      _pll="${_pll} · $(_s "$T_N_SUF_FAIL" "${_pk#net_}")" ;;
      # fix136: the line printed the request as if running while the link was down.
      pending)     _pll="${_pll} · $(_s "$T_N_SUF_WAIT" "${_pk#net_}")" ;;
    esac
  done
  echo "$_pll"
done

# Initial windows: read the real route attributes, since that is the only proof the change
# survived the connectivity stack replacing the route underneath us.
_rt="$(_cfg net_route_tune)"
case "$_rt" in
  ''|off) : ;;
  *)
    # table all: Android keeps each network's default route in its own table, never in
    # main, so reading main reported "no route yet" on every phone.
    # iproute2: the root manager's BusyBox `ip` neither sets nor prints initcwnd.
    _aip=ip; for _ipb in /system/bin/ip /vendor/bin/ip; do [ -x "$_ipb" ] && { _aip="$_ipb"; break; }; done
    _rtl="$("$_aip" route show table all 2>/dev/null | grep '^default' | grep -m1 -oE 'initcwnd [0-9]+ initrwnd [0-9]+')"
    if [ -n "$_rtl" ]; then
      _f "       $T_N_BUF_ON" "$_rt" "$_rtl"
    else
      _f "       $T_N_BUF_OFF" "$_rt"
    fi
    ;;
esac

# Wi-Fi region and scan rate live here too - they are network settings, and putting them
# under a separate WIFI heading split one topic across two sections.
_wcc="$(_cfg wifi_country)"
case "$_wcc" in
  ''|auto) : ;;
  *) case "$(_nverd wifi_country)" in
       failed) _f "       $T_N_REGION_FAIL" "$_wcc" ;;
     esac ;;
esac
_wst="$(_cfg wifi_scan_throttle)"
# Labels match the six rungs asb_net_apply.sh actually applies. The old table predated
# the interval-based rewrite: it called rung 0 "unthrottled" when that rung stops
# background scanning entirely, and said nothing at all for the shipped default (2).
case "$_wst" in
  0) _f "       $T_N_SCAN0" ;;
  1) _f "       $T_N_SCAN1" ;;
  2) _f "       $T_N_SCAN2" ;;
  3) _f "       $T_N_SCAN3" ;;
  4) _f "       $T_N_SCAN4" ;;
  5) _f "       $T_N_SCAN5" ;;
esac
_radio_policy="$(_cfg radio_policy_enable)"
# Derived from the net_wifi_leave ladder (asb_lpm.sh): the old net_handover_* keys are no
# longer in governor.conf, so reading them hid both lines on every current install.
_wleave="$(_cfg net_wifi_leave)"
case "$_wleave" in
  weak|unusable) _handover=1; _handover_active=0 ;;
  aggressive)    _handover=1; _handover_active=1 ;;
  *)             _handover="$(_cfg net_handover_fast)"; _handover_active="$(_cfg net_handover_active)" ;;
esac
case "$_radio_policy" in
  1) _f "       $T_N_RADIO_ON" ;;
  *) _f "       $T_N_RADIO_OFF" ;;
esac
case "$_wleave" in
  weak)       _f "       $T_N_LEAVE_WEAK" "$(_cfg net_wifi_leave_dbm)" ;;
  unusable)   _f "       $T_N_LEAVE_UNUSABLE" ;;
  aggressive) _f "       $T_N_LEAVE_AGGR" ;;
esac
case "$_handover:$_radio_policy" in
  1:1) _f "       $T_N_HO_FAST" ;;
  1:*) _f "       $T_N_HO_STORED" ;;
esac
# The leave watcher runs on every rung, cellular master or not (fix134).
case "$_wleave" in
  weak|unusable|aggressive)
    _hf="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_fallback.sh" status 2>/dev/null || echo unavailable)"
    # The watcher's status is an internal token ("waiting_for_wifi_default_route" stood on the
    # action screen as is, fix150); said in words, the raw token only for something unknown.
    _hfr="$(printf '%s' "$_hf" | sed -n 's/.*rssi=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _hfl="$(printf '%s' "$_hf" | sed -n 's/.*leave_below=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _hfu="$(printf '%s' "$_hf" | sed -n 's/^[a-z_]*_until=\([0-9][0-9]*\).*/\1/p')"
    _hfm=""
    if [ -n "$_hfu" ]; then
      _hfm=$(( (_hfu - $(date +%s)) / 60 )); [ "$_hfm" -lt 0 ] 2>/dev/null && _hfm=0
    fi
    case "$_hf" in
      off) _f "       $T_N_FB_OFF" ;;
      waiting_for_wifi_default_route) _f "       $T_N_FB_WAIT" ;;
      watching*) _f "       $T_N_FB_WATCH" "${_hfr:-?}" "${_hfl:-?}" ;;
      unvalidated_wifi_default_detected*) _f "       $T_N_FB_UNVAL" "${_hfr:-?}" ;;
      cooldown_until=*) _f "       $T_N_FB_COOL" "${_hfm:-?}" ;;
      releasing_wifi_until=*) _f "       $T_N_FB_REL" "${_hfm:-?}" ;;
      *) _f "       $T_N_FB_ACTIVE" "$_hf" ;;
    esac ;;
esac
# 5G only when needed (net_lte_light, fix114): what the screen-on watcher decided.
if [ "$(_cfg net_lte_light)" = "1" ]; then
  _llst="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lte_screenoff.sh" status 2>/dev/null)"
  case "$_llst" in
    *reason=light*) _f "       $T_N_LTE_LIGHT_LTE" ;;
    *unsupported=1*) [ "$(_cfg net_screen_off_lte)" = "1" ] || _f "       $T_N_LTE_STOP" "$(printf '%s\n' "$_llst" | sed -n 's/^last=//p' | cut -c1-90)" ;;
    *light_watch=1*) _f "       $T_N_LTE_LIGHT_5G" ;;
    *nonr=mask*|*nonr=never*) _f "       $T_N_LTE_LIGHT_NONR" ;;
    *)              _f "       $T_N_LTE_LIGHT_IDLE" ;;
  esac
else
  # Off, and the phone is on mobile data with 5G allowed right now: the one place the
  # switch would save something, so say where it is (fix119). Silent on Wi-Fi.
  _lh_if="$(ip route get 1.1.1.1 2>/dev/null | grep -oE 'dev [a-z0-9_.-]+' | head -1 | cut -d' ' -f2)"
  case "$_lh_if" in
    rmnet*|ccmni*|v4-rmnet*|v4-ccmni*)
      [ "$(sh "$MODDIR/runtime/asb_lte_screenoff.sh" nr 2>/dev/null)" = "yes" ] && _f "       $T_N_LTE_LIGHT_HINT" ;;
  esac
fi
if [ "$(_cfg net_screen_off_lte)" = "1" ]; then
  _lte_st="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lte_screenoff.sh" status 2>/dev/null)"
  case "$_lte_st" in
    *unsupported=1*) _f "       $T_N_LTE_STOP" "$(printf '%s\n' "$_lte_st" | sed -n 's/^last=//p' | cut -c1-90)" ;;
    # 5G only when needed holds LTE (its line above says so): not a screen-off park.
    *reason=light*)  : ;;
    *applied=1*)     _f "       $T_N_LTE_PARKED" ;;
    *pending=1*)     _f "       $T_N_LTE_TIMER" ;;
    *)
      # "Allowed" is checked, not assumed from "nothing applied": a restore that failed
      # left 5G off while this line kept saying it was allowed.
      case "$(sh "$MODDIR/runtime/asb_lte_screenoff.sh" nr 2>/dev/null)" in
        no) _f "       $T_N_LTE_NO5G" ;;
        *)  _f "       $T_N_LTE_ALLOWED" ;;
      esac ;;
  esac
fi
  # Which interface is actually carrying traffic - not always rmnet_data0.
  _if="$(ip route get 1.1.1.1 2>/dev/null | grep -oE 'dev [a-z0-9_]+' | head -1 | cut -d' ' -f2)"
  if [ -n "$_if" ]; then
    _rx="$(cat "/sys/class/net/$_if/statistics/rx_bytes" 2>/dev/null)"
    _nl="$(_s "$T_N_ROUTE" "$_if")"
    [ -n "$_rx" ] && _nl="$(_join "$_nl" "$(_s "$T_N_ROUTE_RX" "$(awk -v b="$_rx" 'BEGIN { printf "%d", b / 1048576 }')")")"
    echo "       ${_nl}"
  fi
  _nx=""
  [ "$(_cfg net_mtu_probing)" = on ] && _nx="$(_join "$_nx" "$T_N_MTU")"
  case "$(_cfg net_rps)" in
    little) _nx="$(_join "$_nx" "$T_N_RPS_LITTLE")" ;;
    all)    _nx="$(_join "$_nx" "$T_N_RPS_ALL")" ;;
  esac
  case "$(_cfg net_txqueue)" in
    short)   _nx="$(_join "$_nx" "$T_N_TXQ_SHORT")" ;;
    shorter) _nx="$(_join "$_nx" "$T_N_TXQ_SHORTER")" ;;
  esac
  [ -n "$_nx" ] && _f "       $T_ALSO" "$_nx"
fi

  # Modem LPM: a NETWORK line, gated on LPM, with its own wording.
  #
  # Three things were wrong.
  if [ "$(_feat LPM)" = "1" ] && [ "${_radio_policy:-0}" = "1" ]; then
    _lpm="$(cat /dev/.asb/lpm_mode 2>/dev/null | cut -d'|' -f1)"
    # Third field of the same tag: "active=1" when handover policy is engaged.
    _lpm_active="$(cat /dev/.asb/lpm_mode 2>/dev/null | cut -d'|' -f3 | cut -d'=' -f2)"
    case "$_lpm" in
      fast) _f "       $T_L_FAST" ;;
      save) _f "       $T_L_SAVE" ;;
      night) _f "       $T_L_NIGHT" ;;
      '')   : ;;
      # "normal" is a decision, not an absence of one: with traffic moving, deep modem
      # sleep costs latency in a game and stalls a download, so the module leaves the
      # radio alone. Reported as "normal" with no reason, it read as "nothing happened" -
      # a tester watching it during a heavy game asked why LPM was doing nothing.
      *)    if [ "$_lpm_active" = "1" ]; then
              _f "       $T_L_NORMAL_HO"
            else
              _f "       $T_L_NORMAL"
            fi ;;
    esac
  fi

# Wi-Fi status is not conditional on camera hold.
#
# This block opened with `if camera_hold = 1` and never printed anything about the camera -
# it only wrapped the Wi-Fi section, so the report showed Wi-Fi exactly when the camera was
# streaming and hid it the rest of the time. Both halves are wrong: the information is
# absent when it is useful and present when it is irrelevant.
#
# camera_hold is still read - it is reported in its own line below, where it belongs.
_cam_hold="$(_st camera_hold)"

_wifi_out=""
# Read what the DRIVER actually ended up with, not `settings get global wifi_country_code`.
# That settings key is telephony-derived and the framework keeps rewriting it from the SIM, so
# it reported the SIM's country (IT) while the module's override was live - which looked
# exactly like the tweak had failed.
_wifi_dump="$(dumpsys wifi 2>/dev/null)"
_cc_drv="$(echo "$_wifi_dump" | grep -iE 'mDriverCountryCode' | head -1 | grep -oE '[A-Z]{2}[[:space:]]*$' | tr -d ' ')"
_cc_ovr="$(echo "$_wifi_dump" | grep -iE 'mOverrideCountryCode' | head -1 | grep -oE '[A-Z]{2}[[:space:]]*$' | tr -d ' ')"
_cc_tel="$(echo "$_wifi_dump" | grep -iE 'mTelephonyCountryCode' | head -1 | grep -oE '[A-Z]{2}[[:space:]]*$' | tr -d ' ')"
[ -n "$_cc_drv" ] || _cc_drv="$(cmd -w wifi get-country-code 2>/dev/null | grep -oE '[A-Z]{2}' | head -1)"
_cc_forced=0
[ -f /data/adb/asb/wifi_cc_forced ] && _cc_forced=1
_cc_want=""
for _pf in /data/adb/modules/AutoSystemBoost/profiles/*.sh; do
  [ -f "$_pf" ] || continue
  case "$_pf" in *"/$(cat /data/adb/modules/AutoSystemBoost/current_profile 2>/dev/null).sh") ;; *) continue ;; esac
  _cc_want="$(grep -E '^[[:space:]]*WIFI_COUNTRY=' "$_pf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r"' | tr '[:lower:]' '[:upper:]')"
done

if [ -n "$_cc_drv" ]; then
  _wl="       $(_s "$T_W_REGION" "$_cc_drv")"
  [ "$_cc_forced" = "1" ] && _wl="${_wl}${T_W_FORCED}"
  [ -n "$_cc_tel" ] && [ "$_cc_tel" != "$_cc_drv" ] && _wl="${_wl}  ·  $(_s "$T_W_SIM" "$_cc_tel")"
  _wifi_out="${_wifi_out}${_wl}
"
elif [ "$_cc_forced" = "1" ]; then
  _wifi_out="${_wifi_out}       $(_s "$T_W_REGION_FORCED" "${_cc_ovr:+ ${_cc_ovr}}")
"
fi
  _txq="$(cat /sys/class/net/wlan0/tx_queue_len 2>/dev/null)"
  _lnk="$(echo "$_wifi_dump" | grep -m1 -iE 'mWifiInfo|SSID' | grep -oE '[0-9]+Mbps' | head -1)"
  _wl2=""
  [ -n "$_txq" ] && _wl2="$(_join "$_wl2" "$(_s "$T_W_TXQ" "$_txq")")"
  [ -n "$_lnk" ] && _wl2="$(_join "$_wl2" "$(_s "$T_W_LINK" "$_lnk")")"
  [ -n "$_wl2" ] && _wifi_out="${_wifi_out}       ${_wl2}
"
  _wps="$(_cfg wifi_powersave)"
  # Applied through `iw`; a ROM without it cannot honour the setting, so do not claim it.
  case "$_wps" in screen_off|on|always) command -v iw >/dev/null 2>&1 || _wps=unavailable ;; esac
  case "$_wps" in
    unavailable) _wifi_out="${_wifi_out}       $(_s "$T_W_PS_NA")
" ;;
    screen_off) _wifi_out="${_wifi_out}       $(_s "$T_W_PS_SCR")
" ;;
    on|always)  _wifi_out="${_wifi_out}       $(_s "$T_W_PS_ALWAYS")
" ;;
  esac
if [ -n "$_wifi_out" ]; then
  echo ""
  echo "  📶  ${H_WIFI}"
  printf '%s' "$_wifi_out"
fi
# Camera hold is reported once, in the CAMERA section ("hold ACTIVE ..."); printing it here
# too put a camera line under the Wi-Fi heading.

if [ "$(_feat GPS)" = "1" ]; then
  _agps="$(settings get global assisted_gps_enabled 2>/dev/null)"
  _gl=""
  case "$_agps" in 1) _gl="$(_join "$_gl" "$T_G_ON")" ;; 0) _gl="$(_join "$_gl" "$T_G_OFF")" ;; esac
  _xtra="$(settings get global gps_xtra_server 2>/dev/null)"
  case "$_xtra" in *gpsonextra*) _gl="$(_join "$_gl" "$T_G_XTRA")" ;; esac
  # Heading only with something under it - an empty section looks like a failed read.
  [ -n "$_gl" ] && { echo ""; echo "  🛰  ${H_GPS}"; echo "       ${_gl}"; }
fi

} >>"$(_ao_to net)"
{
echo ""
# If the fail-safe fired, say so first - a user whose blur setting silently stopped
# working deserves to know the module turned it off rather than that it broke.
if [ -f /data/adb/asb/prop_blocks_disabled ]; then
  echo ""
  _f "  ⚠️  $T_BS_HEAD"
  _f "       $T_BS_1"
  _f "       $T_BS_2"
fi
_pbn="$(cat /data/adb/asb/prop_boot_counter 2>/dev/null)"
case "$_pbn" in
  ''|0) : ;;
  *) _f "       $T_BS_CNT" "$_pbn" ;;
esac

# Interface gets its own heading. Blur and animations were reported under SYSTEM next to
# process limits and logging, which put four unrelated things under one word - and the
# WebUI has had them as separate categories for a while now. The report should agree with
# the screen the user just came from.
echo "  🖥  ${H_IFACE}"
if [ "$_blur" = "1" ]; then _f "       $T_I_BLUR_OFF"; else _f "       $T_I_BLUR_STOCK"; fi
# Animations: auto follows blur, so resolve it rather than printing "auto" and leaving
# the reader to work out what that means on this device.
_ui_fx="$(_cfg ui_effects_level)"
case "$_ui_fx" in
  flat|0)  _f "       $T_I_ANIM_SIMPLE" ;;
  stock|1) _f "       $T_I_ANIM_NORMAL" ;;
  *)       [ "$_blur" = "1" ] \
             && _f "       $T_I_ANIM_SIMPLE_AUTO" \
             || _f "       $T_I_ANIM_NORMAL_AUTO" ;;
esac
case "$(_cfg anim_speed)" in
  ''|-1|profile) : ;;
  *) _asc="$(settings get global window_animation_scale 2>/dev/null)"
     case "$_asc" in ''|null|*[!0-9.]*) : ;; *) _f "       $T_I_ANIM_SCALE" "$_asc" ;; esac ;;
esac
case "$(_cfg UX_MANAGE_TIMEOUTS)" in
  1) _f "       $T_I_UISPEED" ;;
esac
case "$(_cfg lockscreen_shortcuts)" in
  clean) _f "       $T_I_LOCK" ;;
esac
# ltpo_video: what it actually did, from its own counters (lowers|touch restores|seconds).
if [ "$(_cfg ltpo_video)" = 1 ] && [ -s /data/adb/asb/ltpo_video.stats ]; then
  IFS='|' read -r _vl _vt _vs < /data/adb/asb/ltpo_video.stats 2>/dev/null
  case "${_vl:-0}${_vs:-0}" in *[!0-9]*) : ;; *)
    _f "       $T_I_VIDHZ" "${_vl:-0}" "$(( ${_vs:-0} / 60 ))" ;;
  esac
fi

} >>"$(_ao_to iface)"
{
# Sleep. Nothing reported this at all, which is a gap on the one subsystem whose whole
# purpose is what happens while nobody is looking - and the night window is learned, so
# the user cannot know it without being told.
echo ""
echo "  🌙  ${H_SLEEP}"
  # The suspend figure first: when it is bad, nothing else in this section matters.
  _aw="$(_st awake_pct_screenoff)"; _awm="$(_st awake_window_min)"
  if [ -n "$_aw" ] && [ "$_aw" -ge 0 ] 2>/dev/null; then
    echo "       ${M_AWAKE}: ${_aw}% (${_awm:-0} ${M_MIN})"
    [ "$_aw" -gt 15 ] 2>/dev/null && echo "       ${M_AWAKE_BAD}"
  fi
  # test64 (owner): the learned night window was used for scheduling but never shown.
  _nsl="$(_st night_sleep_min)"; _nwk="$(_st night_wake_min)"; _nsn="$(_st night_samples)"
  if [ "$(_st night_auto_ready)" = 1 ] && [ "$_nsl" -ge 0 ] 2>/dev/null && [ "$_nsl" -lt 1440 ] && [ "$_nwk" -ge 0 ] 2>/dev/null && [ "$_nwk" -lt 1440 ]; then
    _f "       $T_S_NIGHT_WIN" "$(printf '%02d:%02d' $((_nsl / 60)) $((_nsl % 60)))" "$(printf '%02d:%02d' $((_nwk / 60)) $((_nwk % 60)))" "${_nsn:-?}"
  fi
  # Who did it, by package. Two rows at most: the action report is a summary, asbdiag
  # has the full list. Named whether or not ASB may act on it - a holder the user can
  # see is one they can deal with.
  if [ -s /data/adb/asb/wakelock_apps ]; then
    head -2 /data/adb/asb/wakelock_apps | while IFS='|' read -r _wp _ws _wh _wv; do
      case "$_ws" in ''|*[!0-9]*) continue ;; esac
      [ "$_ws" -ge 120 ] 2>/dev/null || continue
      case "$_wv" in
        restricted) _wvt="$T_WLV_RESTRICTED" ;;
        protected)  _wvt="$T_WLV_PROTECTED" ;;
        muted)      _wvt="$T_WLV_MUTED" ;;
        in_use)     _wvt="$T_WLV_INUSE" ;;
        limited)    _wvt="$T_WLV_LIMITED" ;;
        limit_ignored) _wvt="$T_WLV_LIMIT_IGNORED" ;;
        *)          _wvt="$T_WLV_REPORT" ;;
      esac
      _f "       $T_S_WL_APP" "$_wp" "$((_ws / 60))" "$_wvt"
    done
  fi
  # Multicast keeps the Wi-Fi chip receiving every packet on the network. Ten minutes
  # since the unplug is the same bar the watcher acts at; below it, nothing to say.
  if [ -s /data/adb/asb/wakelock_multicast ]; then
    _mct="$(sed -n 's/^total|//p' /data/adb/asb/wakelock_multicast | head -1)"
    case "$_mct" in ''|*[!0-9]*) _mct=0 ;; esac
    if [ "$_mct" -ge 600 ]; then
      _mch="$(grep -v '^total|' /data/adb/asb/wakelock_multicast | cut -d'|' -f1 | head -2 | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
      # The figure is batterystats' total since the last charge, and it grows while a lock is
      # held whether or not Wi-Fi is on: the OP15 went from 207 to 337 min in three hours with
      # wlan0 down throughout. "The Wi-Fi radio cannot doze" with the radio off was a cost that
      # does not exist (fix142).
      if [ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" != up ]; then
        _f "       $T_S_MC_PAST" "$((_mct / 60))"
      else
        _f "       $T_S_MC" "$((_mct / 60))" "${_mch:-$T_S_MC_NONE}"
      fi
    fi
  fi
  # A VPN over mobile data is the commonest screen-off drain ASB cannot fix: a CPH2769 and an
  # OP12 that both reported worse battery had rmnet/IPA wakelocks at the top for an hour of
  # screen-off, with a VPN app running. Say so, so the drain is not blamed on the module.
  _vpn_if=""
  for _vi in /sys/class/net/tun* /sys/class/net/wg* /sys/class/net/ppp*; do
    [ -e "$_vi" ] || continue
    [ "$(cat "$_vi/operstate" 2>/dev/null)" = "down" ] && continue
    _vpn_if="${_vi##*/}"; break
  done
  if [ -n "$_vpn_if" ] && [ -s /data/adb/asb/wakelock_top ] && \
     head -n 3 /data/adb/asb/wakelock_top | grep -qE '^(rmnet|IPA_CLIENT_APPS_WAN|qcom_rx_wakelock)'; then
    _f "       $T_S_VPN" "$_vpn_if"
  fi
_dz="$(_cfg doze_level)"
case "$_dz" in
  night)
    _nw="/data/adb/asb/night_window.conf"
    if [ -r "$_nw" ]; then
      _nsm="$(grep -E '^sleep_min=' "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
      _nwm="$(grep -E '^wake_min='  "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
      _nns="$(grep -E '^samples='   "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
    fi
    case "$_nsm$_nwm" in
      ''|*[!0-9]*) _f "       $T_S_LEARNING" ;;
      *)
        # Report the window actually used, margins included - printing the raw learned
        # times would not match when the phone changes behaviour.
        _ws=$(( (_nsm + 15) % 1440 )); _we=$(( (_nwm - 20 + 1440) % 1440 ))
        _f "       $T_S_NIGHT" \
          "$(printf '%02d:%02d-%02d:%02d' $((_ws / 60)) $((_ws % 60)) $((_we / 60)) $((_we % 60)))" "${_nns:-?}" ;;
    esac
    [ -f /data/adb/asb/aod_baseline ] && _f "       $T_S_AOD"
    ;;
  moderate)   _f "       $T_S_MOD" ;;
  aggressive) _f "       $T_S_AGGR" ;;
  *)          _f "       $T_S_STOCK" ;;
esac
[ "$PROFILE" = "stock" ] || case "$(_cfg night_quiet_enable)" in
  1) _f "       $T_S_NQ" ;;
esac
_sx=""
[ "$(_cfg wakelock_action)" = 1 ] && _sx="$(_join "$_sx" "$T_S_WL_ACT")"
[ "$(_cfg wakelock_fitness)" = limit ] && _sx="$(_join "$_sx" "$T_S_FIT_LIMIT")"
case "$(_cfg gms_trim)" in
  lite)   _sx="$(_join "$_sx" "$T_S_GMS_LITE")" ;;
  strict) _sx="$(_join "$_sx" "$T_S_GMS_STRICT")" ;;
esac
case "$(_cfg gms_freeze)" in
  safe) _sx="$(_join "$_sx" "$T_S_GMSF_SAFE")" ;;
  more) _sx="$(_join "$_sx" "$T_S_GMSF_MORE")" ;;
  max)  _sx="$(_join "$_sx" "$T_S_GMSF_MAX")" ;;
esac
[ "$(_cfg gnss_trim)" = 1 ] && _sx="$(_join "$_sx" "$T_S_GNSS")"
[ "$(_cfg doze_trim_whitelist)" = 1 ] && _sx="$(_join "$_sx" "$T_S_DOZE_WL")"
[ "$(_cfg night_modem_idle)" = 1 ] && _sx="$(_join "$_sx" "$T_S_NIGHT_MODEM")"
[ -n "$_sx" ] && _f "       $T_ALSO" "$_sx"

} >>"$(_ao_to sleep)"
{
echo ""
# Compact, current Zygisk evidence. fix284: this belongs with Sleep/System integration,
# not between the profile header and thermal/battery readings. link-status is read-only: it neither
# syncs policy nor starts a companion/worker. The collector verdict is shared with WebUI/asbdiag.
_zygisk_info="$(sh "$MODDIR/runtime/asb_zygisk.sh" link-status 2>/dev/null)"
_zygisk_field() {
  printf '%s
' "$_zygisk_info" | awk -F '	' -v k="$1" '$1 == "D" && $2 == "zygisk_observer" && $3 == k { print $4; found=1; exit } END { if (!found) print "unknown" }'
}
_zy_state="$(_zygisk_field link_state)"; [ -n "$_zy_state" ] || _zy_state=unknown
case "$_zy_state" in
  connected) _zy_label="$T_ZY_CONNECTED" ;; confirmed) _zy_label="$T_ZY_CONFIRMED" ;;
  waiting) _zy_label="$T_ZY_WAITING" ;; idle) _zy_label="$T_ZY_IDLE" ;;
  stale) _zy_label="$T_ZY_STALE" ;; quiet) _zy_label="$T_ZY_QUIET" ;; safe) _zy_label="$T_ZY_SAFE" ;;
  rejected) _zy_label="$T_ZY_REJECTED" ;; degraded) _zy_label="$T_ZY_DEGRADED" ;;
  off) _zy_label="$T_ZY_DISABLED" ;; *) _zy_label="$T_ZY_UNKNOWN" ;;
esac
_zy_onoff() { [ "$1" = 1 ] && printf '%s' "$T_ZY_ON" || printf '%s' "$T_ZY_OFF"; }
_f "  🧩  $T_ZY_HEAD" "$_zy_label"
_f "       $T_ZY_EVIDENCE" "$(_zygisk_field state_freshness)" "$(_zygisk_field loaded_processes)" "$(_zygisk_field events_total)" "$(_zygisk_field spawn_events)"
_f "       $T_ZY_FEATURES" "$(_zy_onoff "$(_zygisk_field enabled)")" "$(_zy_onoff "$(_zygisk_field lifecycle_hints)")" "$(_zy_onoff "$(_zygisk_field launch_hints)")" "$(_zy_onoff "$(_zygisk_field spawn_ledger)")" "$(_zygisk_field enabled_packages)"
# test64 (owner log): raw generation numbers and KB told the user nothing.
_zy_pol="$(_zygisk_field policy_generation)"
case "$_zy_pol" in ''|*[!0-9]*) _zy_pol='?' ;; *) [ "$_zy_pol" = "$(_zygisk_field policy_seen_generation)" ] && _zy_pol="$T_ZY_POL_OK" || _zy_pol="$T_ZY_POL_WAIT" ;; esac
_f "       $T_ZY_POLICY" "$_zy_pol" "$(_zygisk_field installed_abis)"
_f "       $T_ZY_COST" "$(_zygisk_field ipc_cpu_ms)" "$(_zygisk_field ipc_wakeups)" "$(_zygisk_field memory_kb | awk '/^[0-9]+$/ { printf "%.0f", $1 / 1024; next } { print }')"
_zy_inv="$(_zygisk_field events_dropped_invalid)"
case "$_zy_inv" in ''|*[!0-9]*|0) : ;; *)
  _f "       $T_ZY_REFUSED" "$_zy_inv" "$(_zygisk_field invalid_reasons | tr -cd 'a-z0-9_=,')" "$(_zygisk_field auth_by_credentials)" "$(_zygisk_field auth_by_peercred)" ;;
esac
if [ "$(_zygisk_field auto_mode)" = 1 ]; then
  _f "       $T_ZY_AUTO"
fi

} >>"$(_ao_to zygisk)"
{
echo ""
echo "  ⚙️  ${H_SYSTEM}"
case "$(_cfg phantom_procs)" in
  relaxed) _f "       $T_Y_BG_RELAX" ;;
  strict)  _f "       $T_Y_BG_STRICT" ;;
esac
case "$(_cfg UX_MANAGE_OEM_TOGGLES)" in
  1) _f "       $T_Y_OEM" ;;
esac
_yx=""
[ "$(_cfg athena_service)" = off ] && _yx="$(_join "$_yx" "$T_Y_ATHENA")"
case "$(_cfg log_level)" in
  stock) _yx="$(_join "$_yx" "$T_Y_LOG_STOCK")" ;;
  0)     _yx="$(_join "$_yx" "$T_Y_LOG_MIN")" ;;
  2|3)   _yx="$(_join "$_yx" "$(_s "$T_Y_LOG_V" "$(_cfg log_level)")")" ;;
esac
[ "$(_cfg lsposed_verbose)" = off ] && _yx="$(_join "$_yx" "$T_Y_LSP")"
[ "$(_cfg mmfeed_off)" = 1 ] && _yx="$(_join "$_yx" "$T_Y_MMFEED")"
[ "$(_cfg kernel_sched_stats)" = off ] && _yx="$(_join "$_yx" "$T_Y_SCHEDSTATS")"
[ "$(_cfg ltpo_force)" = 1 ] && _yx="$(_join "$_yx" "$T_Y_LTPO")"
[ -n "$_yx" ] && _f "       $T_ALSO" "$_yx"

# Live I/O ownership, including optional ADIOS. The helper only reads existing queue
# nodes here; it neither applies a scheduler nor starts a worker.
if [ -r "$MODDIR/runtime/asb_io_scheduler.sh" ]; then
  _io_report="$(MODDIR="$MODDIR" ASB_CONF="$MODDIR/config/governor.conf" sh "$MODDIR/runtime/asb_io_scheduler.sh" status 2>/dev/null)"
  _io_line="$(printf '%s\n' "$_io_report" | sed -n 's/^io_scheduler|//p' | head -1)"
  _io_opts="$(printf '%s\n' "$_io_report" | sed -n 's/^io_scheduler_options|//p' | head -1)"
  if [ -n "$_io_line" ]; then
    _io_oldifs="$IFS"; IFS='|'; set -- $_io_line; IFS="$_io_oldifs"
    _f "       $T_Y_IO" "${2:-unknown}" "${3:-unknown}" "${4:-none}"
    case " $_io_opts " in
      *' adios '*) _f "       $T_Y_IO_ADIOS" ;;
      *) _f "       $T_Y_IO_NOADIOS" ;;
    esac
  fi
fi

# Haptics. The numbers that matter are the OEM stepless values actually in force, not
# the level we asked for - a rejected write would leave the two disagreeing.
_hap="$(_cfg haptic_strength)"
_hap_t="$(_cfg haptic_touch_strength)"
case "$_hap" in
  ''|-1|auto|stock) _f "       $T_Y_VIB_STOCK" ;;
  0|off)            _f "       $T_Y_VIB_OFF" ;;
  *)
    _hap_live="$(settings get system notification_stepless_vibration_intensity 2>/dev/null)"
    _hap_l="$(_s "$T_Y_VIB" "$_hap")"
    case "$_hap_live" in ''|null) : ;; *) _hap_l="$(_join "$_hap_l" "$(_s "$T_Y_VIB_LIVE" "$_hap_live")")" ;; esac
    case "$_hap_t" in
      ''|-1|auto) _hap_l="$(_join "$_hap_l" "$T_Y_TOUCH_FOLLOW")" ;;
      0)          _hap_l="$(_join "$_hap_l" "$T_Y_TOUCH_OFF")" ;;
      *)          _hap_l="$(_join "$_hap_l" "$(_s "$T_Y_TOUCH" "$_hap_t")")" ;;
    esac
    printf '       %s\n' "$_hap_l" ;;
esac

# Every category, not the six that happened to be hard-coded here. Wrapped by hand
# because a single 20-item line is unreadable on a phone.
# With a label: a bare "CPU · VM · AUDIO" block under SYSTEM did not say what it listed.
_cats=""; _catn=0; _catline=""; _catout=""
for _c in CPU VM AUDIO BT NFC CAMERA MEDIA NET WIFI GPS KERNEL LOG LPM \
          RADIO_IMS DISPLAY FPS SECURITY BG_TRIM VENDOR_OVERLAY SOTER_REPAIR; do
  [ "$(_feat "$_c")" = "1" ] || continue
  _catline="$(_join "$_catline" "$_c")"
  _catn=$((_catn + 1))
  if [ "$_catn" -ge 5 ]; then
    _catout="${_catout}         ${_catline}
"
    _catline=""; _catn=0
  fi
done
[ -n "$_catline" ] && _catout="${_catout}         ${_catline}
"
if [ -n "$_catout" ]; then
  _f "       $T_Y_MODULES"
  printf '%s' "$_catout"
fi
# Magisk does its magic mounts in a private namespace, so /proc/mounts read from here shows
# zero entries for the module even when the overlay is perfectly live - on KernelSU the same
# grep finds them.
_mnt="$(grep -c 'AutoSystemBoost' /proc/mounts 2>/dev/null)"
case "$_mnt" in ''|*[!0-9]*) _mnt=0 ;; esac
_ovl_live=0
# Probe one file PER overlaid domain, not a single DSP library.
#
# The old probe checked only libz_asbdsp.so. On a device where the DSP overlay lands but
# the camera one does not, this reported "overlay: live" while the camera kept reading
# the stock tone table - which is exactly the state the user hit: WebUI showed the
# retouch list enabled, the grader had run, and the camera saw none of it.
#
# Counting domains separately turns "the overlay works" into "which parts of it work",
# which is the question a partial mount actually raises.
_ovl_dom=0; _ovl_miss=""
for _op in /vendor/lib64/soundfx/libz_asbdsp.so /vendor/lib/soundfx/libz_asbdsp.so; do
  [ -f "$_op" ] && { _ovl_live=1; _ovl_dom=$(( _ovl_dom + 1 )); break; }
done
if _camg -q "org.telegram.messenger" /odm/etc/camera/config/video_beauty_default_config 2>/dev/null; then
  _ovl_live=1; _ovl_dom=$(( _ovl_dom + 1 ))
else
  _ovl_miss="${_ovl_miss} camera"
fi
_krn="$(uname -r 2>/dev/null | cut -d- -f1)"
if [ "$_mnt" -gt 0 ] 2>/dev/null; then
  _sysl="       $(_s "$T_Y_OVL_MNT" "$_mnt")"
elif [ "$_ovl_live" = "1" ]; then
  _sysl="       $T_Y_OVL_LIVE"
  # Name the domain that did NOT land, or the line reads as full success.
  [ -n "$_ovl_miss" ] && \
    _sysl="       $(_s "$T_Y_OVL_PART" "$_ovl_miss")"
else
  _sysl="       $T_Y_OVL_NONE"
fi
[ -n "$_krn" ] && _sysl="${_sysl}  ·  $(_s "$T_Y_KERNEL" "$_krn")"
_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
if [ -n "$_up" ]; then
  _sysl="${_sysl}  ·  $(_s "$T_Y_UP" "$((_up / 3600))" "$(((_up % 3600) / 60))")"
fi
printf '%s\n' "$_sysl"


} >>"$(_ao_to system)"
{
_abo="$(cat /data/adb/asb/auto_battery_origin 2>/dev/null)"
if [ -n "$_abo" ]; then
  echo ""
  echo "  🔋  ${H_BATT}"
  _f "       $T_AB" "$_abo"
fi
} >>"$(_ao_to batt)"
{
# Owner 12.12: the screen told what each section does, never what ASB is made of on this phone -
# kernel, root, Zygisk provider, how far the settings moved from ASB's own and which experiments
# are on. File reads only; the battery figure is the charge controller's own estimate.
_st_adb="${ASB_ST_ADB:-/data/adb}"; _st_caps="${ASB_ST_CAPS:-/sys/kernel/krilikd/caps}"
_st_ps="${ASB_ST_PS:-/sys/class/power_supply/battery}"
echo ""
_f "  🧬  $T_ST_HEAD"
_st_k="$(uname -r 2>/dev/null | cut -d- -f1)"
if [ -r "$_st_caps" ]; then
  _st_t="$(sed -n 's/^tokens=//p' "$_st_caps" | head -n 1 | tr -cd 'A-Z0-9_ ')"
  set -- $_st_t; _st_n=$#; _st_l="$(printf '%s\n' "$_st_t" | awk '{ for (i = 1; i <= NF && i <= 6; i++) printf "%s%s", (i > 1 ? " " : ""), $i; if (NF > 6) printf " …" }')"
  _f "       $T_ST_KRN" "${_st_k:-?}" "$_st_n" "${_st_l:--}"
else
  _f "       $T_ST_KRN_OTHER" "${_st_k:-?}"
fi
_st_r=""
[ -d "$_st_adb/ap" ] && _st_r=APatch
[ -d "$_st_adb/ksu" ] && _st_r=KernelSU
[ -f "$_st_adb/magisk/magisk" ] && _st_r=Magisk
_st_l="$(_s "$T_ST_ROOT" "${_st_r:-?}")"
{ [ -e /sys/kernel/susfs ] || [ -x "$_st_adb/ksu/bin/ksu_susfs" ]; } && _st_l="$(_join "$_st_l" SUSFS)"
for _st_m in krisusfs:KriSUSFS krisufs:KriSUSFS krintegrity:KRINTEGRITY; do
  _st_p="$_st_adb/modules/${_st_m%%:*}"
  [ -r "$_st_p/module.prop" ] && [ ! -e "$_st_p/disable" ] || continue
  _st_l="$(_join "$_st_l" "${_st_m#*:} $(sed -n 's/^version=//p' "$_st_p/module.prop" | head -n 1 | tr -cd 'A-Za-z0-9._-' | cut -c1-16)")"
done
for _st_m in krizygisk zygisksu rezygisk onyxzygisk yukizygisk; do
  _st_p="$_st_adb/modules/$_st_m/module.prop"
  [ -r "$_st_p" ] && [ ! -e "$_st_adb/modules/$_st_m/disable" ] || continue
  # test64 (owner log): KriZygisk's bold-letter name stripped down to "-"; read it as plain letters.
  _st_nm="$(sed -n 's/^name=//p' "$_st_p" | head -n 1 | (_z="$MODDIR/runtime/asb_zygisk_providers.sh"; [ -r "$_z" ] && . "$_z" && _zp_unbold || cat) | tr -cd 'A-Za-z0-9 ._-' | sed 's/^[ ._-]*//' | cut -c1-24)"
  _st_l="$(_join "$_st_l" "$(_s "$T_ST_ZYG" "${_st_nm:-$_st_m}" "$(sed -n 's/^version=//p' "$_st_p" | head -n 1 | tr -cd 'A-Za-z0-9._-' | cut -c1-16)")")"
  break
done
printf '       %s\n' "$_st_l"
# Same rule as _cfg: the first line of a key counts.
set -- $(awk 'NR == FNR { if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { k = $0; sub(/=.*/, "", k); v = $0; sub(/^[^=]*=/, "", v); gsub(/[ \r]/, "", v); if (!(k in d)) d[k] = v }; next }
  /^[ \t]*[A-Za-z_][A-Za-z0-9_]*=/ { k = $0; sub(/^[ \t]*/, "", k); sub(/=.*/, "", k); if (!(k in d) || (k in s)) next
    s[k] = 1; n++; v = $0; sub(/^[^=]*=/, "", v); gsub(/[ \r]/, "", v); if (v != d[k]) c++ }
  END { print c + 0, n + 0 }' "$MODDIR/config/governor.conf.shipped" "$MODDIR/config/governor.conf" 2>/dev/null)
if [ "${2:-0}" -gt 0 ] 2>/dev/null; then
  if [ "$1" -gt 0 ]; then _f "       $T_ST_CHANGED" "$1" "$2"; else _f "       $T_ST_SAME" "$2"; fi
fi
_st_x=""
case "$(_cfg touch_report_rate)" in save|game|extreme) _st_x="$(_join "$_st_x" "$(_s "$T_ST_X_TOUCH" "$(_cfg touch_report_rate)")")" ;; esac
[ "$(_cfg doze_level)" = extreme ] && _st_x="$(_join "$_st_x" "$T_ST_X_DOZE")"
[ "$(_cfg app_freezer)" = on ] && _st_x="$(_join "$_st_x" "$T_ST_X_FREEZE")"
[ "$(_cfg dsp_ring_vendor)" = on ] && _st_x="$(_join "$_st_x" "$T_ST_X_RING")"
[ -n "$_st_x" ] && _f "       $T_ST_EXP" "$_st_x"
_st_cf="$(cat "$_st_ps/charge_full" 2>/dev/null)"; _st_cd="$(cat "$_st_ps/charge_full_design" 2>/dev/null)"
_st_cc="$(cat "$_st_ps/cycle_count" 2>/dev/null)"
case "$_st_cf$_st_cd" in ''|*[!0-9]*) : ;; *)
  if [ "$_st_cd" -gt 0 ] && [ "$_st_cf" -gt 0 ]; then
    _st_h=$(( _st_cf * 100 / _st_cd ))
    if [ "$_st_h" -ge 30 ] && [ "$_st_h" -le 130 ]; then
      case "$_st_cc" in ''|*[!0-9]*) _f "       $T_ST_BATT_NC" "$_st_h" ;; *) _f "       $T_ST_BATT" "$_st_h" "$_st_cc" ;; esac
    fi
  fi ;;
esac
} >>"$(_ao_to stack)"
if [ -n "$_ao" ]; then
  for _aos in stack iface net camera audio sleep batt memory zygisk system; do
    [ -s "$_ao/$_aos" ] && cat "$_ao/$_aos"
  done
  rm -rf "$_ao"; trap - EXIT
fi


# ── Configured vs actually applied ────────────────────────────────────────────── The sections
# above report what the config ASKS for.
# A setting that silently does nothing is invisible everywhere else - that is precisely how
# "DSP +9 dB" shipped for weeks next to a library that was never installed.
_bad=""
_add_bad() { _bad="${_bad}${_bad:+
}       $1"; }

# Per-category tally for "CHECKED ON THE DEVICE" (the WebUI's nine categories).
# _lc CAT ok|bad|nosup|wait [text]: bad also lands in NOT APPLIED with its text; nosup
# collects the name; wait = set in WebUI after this boot, takes effect after a reboot;
# link = stored and applied the moment its link (Wi-Fi or mobile) comes up - not a reboot.
for _lcc in iface feel net camera audio battery kernel zygisk ui; do
  eval "_lc_n_$_lcc=0 _lc_ok_$_lcc=0 _lc_ns_$_lcc=0 _lc_w_$_lcc=0 _lc_l_$_lcc=0"
done
_lc_nosup=""
_lc() {
  eval "_lc_n_$1=\$((_lc_n_$1 + 1))"
  case "$2" in
    ok)    eval "_lc_ok_$1=\$((_lc_ok_$1 + 1))" ;;
    nosup) eval "_lc_ns_$1=\$((_lc_ns_$1 + 1))"
           [ -z "$3" ] || _lc_nosup="${_lc_nosup}${_lc_nosup:+, }$3" ;;
    wait)  eval "_lc_w_$1=\$((_lc_w_$1 + 1))" ;;
    link)  eval "_lc_l_$1=\$((_lc_l_$1 + 1))" ;;
    *)     [ -z "$3" ] || _add_bad "$3" ;;
  esac
}
# An existing check counts as one item whatever number of lines it adds to NOT APPLIED.
_lc_begin() { _lc_cat="$1"; _lc_mark="$_bad"; }
_lc_end() { if [ "$_bad" = "$_lc_mark" ]; then _lc "$_lc_cat" ok; else _lc "$_lc_cat" bad; fi; }
# Read-only properties only change at boot: a WebUI change made after this boot is "after
# reboot", not a failure.
_lc_boot="$(( $(date +%s) - $(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0) ))"
_lc_cfgt="$(stat -c %Y "$MODDIR/config/governor.conf" 2>/dev/null || echo 0)"
_lc_boot_chk() {   # CAT CONDITION-RESULT(0/1) TEXT
  if [ "$2" = 0 ]; then _lc "$1" ok
  elif [ "${_lc_cfgt:-0}" -gt "${_lc_boot:-0}" ] 2>/dev/null; then _lc "$1" wait
  else _lc "$1" bad "$3"; fi
}

# governor process
[ "$PROFILE" = "stock" ] || _lc_begin battery
[ "$PROFILE" = "stock" ] || pgrep -f 'asb_governor|/asb$' >/dev/null 2>&1 || _add_bad "$T_B_GOV"
[ "$PROFILE" = "stock" ] || _lc_end

# audio profile -> UHQA property
if [ "$_a_prof" = "hifi" ]; then
  _lc_begin audio
  [ "$(getprop persist.audio.uhqa 2>/dev/null)" = "1" ] || _add_bad "$T_B_UHQA"
  _lc_end
fi

# media loudness -> the reshape leaves a marker in the table it rewrote
if [ "$_a_loud" != "stock" ]; then
  _lc_begin audio
  grep -q 'ASB:VOLCURVE' /vendor/etc/default_volume_tables.xml 2>/dev/null \
    || _add_bad "$(_s "$T_B_LOUD" "$_a_loud")"
  _lc_end
fi

# DSP -> library staged AND registered; either half missing means silence
if [ "$_a_dsp" != "off" ]; then
  _lc_begin audio
  [ "$_dsp_so" = "1" ] || _add_bad "$(_s "$T_B_DSP_LIB" "$_a_dsp")"
  # Two different failures hide behind "not registered", and they need different fixes: the
  # staged copy under /data/adb/asb/odm_patched is what install.sh patches, and a bind mount is
  # what makes it the live file.
  # Patched-but-not-bound means the mount was skipped (bootloop fuse, or the boot counter
  # tripped); not-patched-at-all means install never ran the registration.
  _reg_live=0; _reg_stage=0
  for _ec in $(_asb_effect_files); do
    grep -q 'asb_loudness' "$_ec" 2>/dev/null && { _reg_live=1; break; }
  done
  # Search the whole staged tree AND the module overlay.
  # The old two-path probe missed every device whose effects config lives under a per-SKU
  # directory (sku_cliffs, sku_pineapple, ...), so a registration that had actually landed was
  # still reported as "install never ran the registration" - the wrong fix for the user to be
  # told to apply.
  for _ec in $(find /data/adb/asb/odm_patched \
                    /data/adb/modules/AutoSystemBoost/system \
                    -type f -name 'audio_effects*.xml' 2>/dev/null); do
    grep -q 'asb_loudness' "$_ec" 2>/dev/null && { _reg_stage=1; break; }
  done
  if [ "$_reg_live" != "1" ]; then
    if [ "$_reg_stage" = "1" ]; then
      _add_bad "$(_s "$T_B_DSP_BIND" "$_a_dsp")"
      [ -f /data/adb/asb/vendor_overlay_blocked ] \
        && _add_bad "$T_B_DSP_FUSE"
    else
      _add_bad "$(_s "$T_B_DSP_REG" "$_a_dsp")"
    fi
  fi
  [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = "1" ] \
    || _add_bad "$(_s "$T_B_DSP_EN" "$_a_dsp")"
  _lc_end
fi
# DSP -> effect registered in AudioFlinger. With the DSP on and the current route selected the
# attach daemon holds the effect at all times (idle included); not in the dump means nothing is
# processed although every file above is in place (06.12 field log: attacher ✗, "5/5").
if [ "$_a_dsp" != "off" ] && [ "${_dsp_on:-0}" = "1" ] && [ "${_dsp_ra:-}" = "1" ]; then
  _lc_begin audio
  _dsp_af="$_dsp_wh"
  if [ -z "$_dsp_af" ] && [ "$_dsp_attacher" != "✗" ] && [ -r "$MODDIR/runtime/asb_dsp_live.sh" ]; then
    . "$MODDIR/runtime/asb_dsp_live.sh"
    _dsp_af="$(asb_dsp_live_where "" "$_dsp_rt")"
  fi
  case "$_dsp_attacher:$_dsp_af" in
    "✗:"*|*:where=none*) _add_bad "$(_s "$T_B_DSP_AF" "$_a_dsp" "$_dsp_attacher")" ;;
  esac
  _lc_end
fi

# blur -> report WHICH properties took, not just that something did not.
# If the persist ones land and the ro ones do not, the root manager's resetprop cannot touch
# read-only properties on this setup - which is a completely different problem from "the tweak
# did not run".
if [ "$_blur" = "1" ]; then
  _lc_begin iface
  # The real switch first. If persist.sys.sf.disable_blurs is 1, SurfaceFlinger has blur
  # off regardless of the capability/oplus keys, so that alone means applied.
  _b_sf="$(getprop persist.sys.sf.disable_blurs 2>/dev/null)"
  _b_ro_bad=0; _b_ro_n=0
  for _bp in ro.surface_flinger.supports_background_blur:0 \
             ro.surface_flinger.media_panel_bg_blur:0 \
             ro.oplus.display.disable.volume_blur:1 \
             ro.oplus.gaussianlevel:0 \
             ro.launcher.blur.appLaunch:0; do
    _bn="${_bp%:*}"; _bw="${_bp##*:}"
    _bv="$(getprop "$_bn" 2>/dev/null)"
    [ -n "$_bv" ] || continue
    _b_ro_n=$((_b_ro_n + 1))
    [ "$_bv" = "$_bw" ] || _b_ro_bad=$((_b_ro_bad + 1))
  done
  _b_ps_bad=0
  [ "$(getprop persist.sys.oplus.anim_level 2>/dev/null)" = "0" ] || _b_ps_bad=$((_b_ps_bad + 1))
  [ "$(getprop persist.sys.oplus.material_blur_switch 2>/dev/null)" = "false" ] || _b_ps_bad=$((_b_ps_bad + 1))

  # persist.sys.sf.disable_blurs is authoritative: if it is 1, blur is off at the
  # SurfaceFlinger level and we are done, whatever the capability keys say.
  if [ "$_b_sf" = "1" ]; then
    :   # applied
  else
    _sp_has=0
    for _spf in /data/adb/modules/AutoSystemBoost/system.prop "$MODDIR/system.prop"; do
      grep -q '^persist.sys.sf.disable_blurs=1' "$_spf" 2>/dev/null && { _sp_has=1; break; }
    done
    if [ "$_sp_has" = "1" ]; then
      _add_bad "$T_B_BLUR_PROP"
    else
      _add_bad "$(_s "$T_B_BLUR_UNSET" "$_b_ro_bad" "$_b_ro_n")"
    fi
  fi
  _lc_end
fi

# wi-fi -> driver domain.
# The check below used to assert a hardcoded "CR", so on every device that has ever had a SIM
# in it this line was guaranteed to fire - a permanent false alarm sitting in NOT APPLIED next
# to two real findings.
if [ "$(_feat WIFI)" = "1" ] && [ -n "$_cc_drv" ] && [ -n "$_cc_want" ]; then
  if [ "$_cc_drv" = "$_cc_want" ]; then _lc net ok
  else _lc net bad "$(_s "$T_B_WIFI" "$_cc_want" "$_cc_drv")"; fi
fi

# camera -> the retouch list is the visible half of the camera patch
if [ "$(_feat CAMERA)" = "1" ] && [ "${_c_lvl:-0}" -gt 0 ] 2>/dev/null; then
  _lc_begin camera
  [ "${_vb_n:-0}" -ge 7 ] 2>/dev/null \
    || _add_bad "$(_s "$T_B_CAM" "${_vb_n:-0}" "${_vb_live:-$T_B_NOCFG}")"
  _lc_end
fi
# ── Probes for settings that have no line above (fix: Action = enabled vs working) ──────────
# Every probe is read-only and reads only what the setting's own writer leaves behind.

# feel: LTPO bind / touch watcher / peak force / video watcher
if [ "$(_cfg ltpo_force)" = 1 ]; then
  if [ -f /data/adb/asb/ltpo_bind.active ] || pgrep -f asb_ltpo_touch.sh >/dev/null 2>&1; then _lc feel ok
  else _lc feel bad "$(_s "$T_LC_OFF" ltpo_force)"; fi
  if [ "$(_cfg ltpo_peak_force)" = 1 ]; then
    if [ -f /data/adb/asb/ltpo_peak_force.unsupported ]; then _lc feel nosup ltpo_peak_force
    elif grep -qE '^state=(forced|idle)' /data/adb/asb/ltpo_peak_force.state 2>/dev/null; then _lc feel ok
    else _lc feel wait; fi
  fi
fi
if [ "$(_cfg ltpo_video)" = 1 ]; then
  if pgrep -f 'asb_ltpo_video.sh watch' >/dev/null 2>&1; then _lc feel ok
  elif [ -f /data/adb/asb/ltpo_video.covered ] && [ "$(_cfg ltpo_force)" = 1 ]; then _lc feel ok
  else _lc feel bad "$(_s "$T_LC_OFF" ltpo_video)"; fi
fi

# net: what asb_net_apply recorded per request (last row per key wins)
_lc_nv=/data/adb/asb/net_apply_result
if [ -f "$_lc_nv" ]; then
  while IFS='=' read -r _lck _lcv; do
    case "$_lck" in ''|net_handover_active) continue ;; esac
    case "$_lcv" in
      ok) _lc net ok ;;
      failed) _lc net bad "$(_s "$T_LC_OFF" "$_lck")" ;;
      unsupported|unavailable) _lc net nosup "$_lck" ;;
      pending) _lc net link ;;
    esac
  done <<LCNET
$(awk -F'=' 'NF >= 2 && $1 ~ /^[a-z_]+$/ { v[$1] = $2; if (!($1 in o)) { o[$1] = ++n; k[n] = $1 } } END { for (i = 1; i <= n; i++) print k[i] "=" v[k[i]] }' "$_lc_nv" 2>/dev/null)
LCNET
fi
case "$(_cfg net_rps)" in
  little|all)
    if [ ! -e /proc/sys/net/core/rps_sock_flow_entries ]; then _lc net nosup net_rps
    elif [ "$(cat /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null)" -ge 32768 ] 2>/dev/null; then _lc net ok
    else _lc net bad "$(_s "$T_LC_OFF" net_rps)"; fi ;;
esac
for _lck in net_lte_light net_screen_off_lte; do
  [ "$(_cfg "$_lck")" = 1 ] || continue
  if [ -f /data/adb/asb/lte_screenoff.unsupported ]; then _lc net nosup "$_lck"
  elif [ "$_lck" = net_screen_off_lte ]; then _lc net ok
  elif [ -f /data/adb/asb/lte_light.nonr ]; then _lc net nosup "$_lck"
  elif [ -s /data/adb/asb/lte_light.pid ] && { tr '\000' ' ' < "/proc/$(cat /data/adb/asb/lte_light.pid)/cmdline"; } 2>/dev/null | grep -q 'asb_lte_screenoff\.sh'; then _lc net ok
  else _lc net bad "$(_s "$T_LC_OFF" "$_lck")"; fi
done
if grep -qx 'on=1' /data/adb/asb/gnss_xtra/state 2>/dev/null; then
  case "$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_gnss_xtra.sh" status 2>/dev/null | sed -n 's/^state=//p')" in
    active) _lc net ok ;;
    after_reboot) _lc net wait ;;
    *) _lc net bad "$(_s "$T_LC_OFF" gnss_xtra)" ;;
  esac
fi
if [ "$(_cfg net_calls_2g)" = 1 ]; then
  _c2st="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_calls_2g.sh" status 2>/dev/null)"
  case "$_c2st" in
    *helper=missing*) _lc net nosup net_calls_2g ;;
    *=blocked*) _lc net bad "$(_s "$T_LC_OFF" net_calls_2g)" ;;
    *=allowed*) _lc net ok ;;
  esac
fi
if [ -f /data/adb/asb/aa_wifi/on ]; then
  case "$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_aa_wifi.sh" status 2>/dev/null)" in
    *watch=no*) _lc net bad "$(_s "$T_LC_OFF" aa_wifi)" ;;
    *) _lc net ok ;;
  esac
fi
if grep -qx 'on=1' /data/adb/asb/cn_gms/state 2>/dev/null; then
  case "$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_cn_gms.sh" status 2>/dev/null | sed -n 's/^state=//p')" in
    active) _lc net ok ;;
    after_reboot) _lc net wait ;;
    *) _lc net bad "$(_s "$T_LC_OFF" cn_gms)" ;;
  esac
fi

# camera: preview noise reduction property
case "$(_cfg CAMERA_PREVIEW_TNR)" in
  on|off)
    _lcw=0; [ "$(_cfg CAMERA_PREVIEW_TNR)" = on ] && _lcw=1
    if [ "$(getprop persist.camera.tnr.preview 2>/dev/null)" = "$_lcw" ] \
       || [ "$(getprop persist.vendor.camera.tnr.preview 2>/dev/null)" = "$_lcw" ]; then _lc camera ok
    else _lc camera bad "$(_s "$T_LC_DRIFT" persist.camera.tnr.preview "$_lcw" "$(getprop persist.camera.tnr.preview 2>/dev/null)")"; fi ;;
esac

# audio: the lines in the AUDIO section already measured these; count them here
if [ "$(_cfg audio_remove_volume_limit)" = 1 ]; then
  case "$_a_safe_state" in
    SAFE_MEDIA_VOLUME_ACTIVE) _lc audio bad "$(_s "$T_LC_OFF" audio_remove_volume_limit)" ;;
    SAFE_MEDIA_VOLUME_DISABLED|SAFE_MEDIA_VOLUME_INACTIVE) _lc audio ok ;;
    *) if [ "$_a_safe_prop" = true ]; then _lc audio ok; else _lc audio wait; fi ;;
  esac
fi
case "$_a_rs" in
  high|max)
    _lcv="$(getprop ro.audio.resampler.psd.stopband 2>/dev/null)"; _lcw=1
    [ "$_lcv" = "$_a_rs_sb" ] && _lcw=0
    _lc_boot_chk audio "$_lcw" "$(_s "$T_LC_DRIFT" ro.audio.resampler.psd.stopband "$_a_rs_sb" "${_lcv:-?}")" ;;
esac
case "$_a_vs" in
  stock) : ;;
  *) if [ -z "$_a_vs_live" ]; then :
     elif [ "$_a_vs_live" = "$_a_vs" ]; then _lc audio ok
     elif [ -n "$_a_vs_live" ] && [ "$(getprop ro.config.media_vol_steps 2>/dev/null)" = "$_a_vs" ]; then _lc audio nosup media_vol_steps
     else _lc_boot_chk audio 1 "$(_s "$T_LC_DRIFT" media_vol_steps "$_a_vs" "${_a_vs_live:-?}")"; fi ;;
esac
case "$(_cfg bt_absvol_mode)" in
  on|disabled)
    if [ "$(getprop persist.bluetooth.disableabsvol 2>/dev/null)" = true ]; then _lc audio ok
    else _lc audio bad "$(_s "$T_LC_DRIFT" persist.bluetooth.disableabsvol true "$(getprop persist.bluetooth.disableabsvol 2>/dev/null)")"; fi ;;
esac
case "$(_cfg bt_a2dp_offload)" in
  on|off)
    _lcw=true; [ "$(_cfg bt_a2dp_offload)" = on ] && _lcw=false
    if [ "$(getprop persist.bluetooth.a2dp_offload.disabled 2>/dev/null)" = "$_lcw" ]; then _lc audio ok
    else _lc audio bad "$(_s "$T_LC_DRIFT" persist.bluetooth.a2dp_offload.disabled "$_lcw" "$(getprop persist.bluetooth.a2dp_offload.disabled 2>/dev/null)")"; fi ;;
esac

# battery: night charge hold and the GMS component freeze
if [ "$(_cfg night_charge_enable)" = 1 ]; then
  case "$(sed -n 's/^state=//p' /data/adb/asb/night_charge.status 2>/dev/null | head -1)" in
    write_failed|restore_failed) _lc battery bad "$(_s "$T_LC_REFUSED" night_charge "$(sed -n 's/^state=//p' /data/adb/asb/night_charge.status 2>/dev/null | head -1)")" ;;
    not_exposed) _lc battery nosup night_charge ;;
    '') _lc battery wait ;;
    *) _lc battery ok ;;
  esac
fi
case "$(_cfg gms_freeze)" in
  safe|more|max)
    if [ -s /data/adb/asb/gms_components_frozen ]; then _lc battery ok
    else _lc battery bad "$(_s "$T_LC_OFF" gms_freeze)"; fi ;;
esac

# ui: log silence, MM feed bind, Athena
if [ "$(_cfg log_level)" = 0 ]; then
  if [ "$(getprop persist.log.tag 2>/dev/null)" = S ]; then _lc ui ok
  else _lc ui bad "$(_s "$T_LC_DRIFT" persist.log.tag S "$(getprop persist.log.tag 2>/dev/null)")"; fi
fi
if [ "$(_cfg mmfeed_off)" = 1 ]; then
  if [ -f /data/adb/asb/mmfeed_bind.active ]; then _lc ui ok
  else
    case "$(cat /data/adb/asb/mmfeed_state 2>/dev/null | tr -d ' \r\n')" in
      already)
        # "Ships closed" is what the installer saw: a system update can open the list again.
        _mf_open=0
        for _mf_f in /my_product /odm /vendor /system_ext /product; do
          [ -f "$_mf_f/etc/Multimedia_Feedback_List.xml" ] || continue
          grep -q '<isOpen>[[:space:]]*true' "$_mf_f/etc/Multimedia_Feedback_List.xml" 2>/dev/null && _mf_open=1
          break
        done
        if [ "$_mf_open" = 1 ]; then _lc ui bad "$(_s "$T_LC_OFF" mmfeed_off)"; else _lc ui ok; fi ;;
      unsupported) _lc ui nosup mmfeed_off ;;
      ready)       _lc ui wait ;;
      *)           _lc ui bad "$(_s "$T_LC_OFF" mmfeed_off)" ;;
    esac
  fi
fi
if [ "$(_cfg athena_service)" = off ]; then
  if [ -f /data/adb/asb/athena_prev ]; then _lc ui ok; else _lc ui bad "$(_s "$T_LC_OFF" athena_service)"; fi
fi

# zygisk: the shared link verdict
if [ "$(_cfg zygisk_enabled)" = 1 ]; then
  case "$_zy_state" in
    connected|confirmed|quiet) _lc zygisk ok ;;
    rejected|degraded|stale|safe) _lc zygisk bad "$(_s "$T_LC_REFUSED" zygisk "$_zy_state")" ;;
    *) _lc zygisk wait ;;
  esac
fi

# settings / sysfs writes: the latest ledger result per key (as asbdiag's REFUSED verdict)
while IFS='|' read -r _lcc _lck _lcv; do
  case "$_lcv" in
    applied|already_set) _lc "$_lcc" ok ;;
    not_writable|readback_mismatch) _lc "$_lcc" bad "$(_s "$T_LC_REFUSED" "$_lck" "$_lcv")" ;;
    unsupported) _lc "$_lcc" nosup "$_lck" ;;
  esac
done <<LCLED
$(awk -F'|' '
  $2 == "reconcile" || $2 == "trial" { next }
  $2 == "settings" && ($3 == "network_recommendations_enabled" ||
      $3 == "cloud_dns_happy_eyeballs_priority_enabled" || $3 == "assisted_gps_enabled" ||
      $3 ~ /^gps_xtra_server(_[12])?$/ || $3 ~ /^ntp_server(_[234])?$/) { next }
  $2 != "settings" && $2 != "sysfs" { next }
  { k = $2 "/" $3; if (!(k in o)) { o[k] = ++n; ks[n] = k }; last[k] = $7 }
  END {
    split("window_animation_scale transition_animation_scale animator_duration_scale long_press_timeout display_memory_information_recent_task oost_recent_task_radius_dp smooth_corner_enabled oost_navigation_handle_auto_hide", a, " "); for (i in a) cat[a[i]] = "iface"
    split("notification_stepless_vibration_intensity touch_stepless_vibration_intensity haptic_feedback_intensity pointer_speed gesture_mistouch_prevention_enable display_memc_game_enable display_dc_settings_switch", a, " "); for (i in a) cat[a[i]] = "feel"
    split("wifi_scan_interval_ms network_avoid_bad_wifi", a, " "); for (i in a) cat[a[i]] = "net"
    cat["wifi_scan_throttle_enabled"] = "audio"
    for (i = 1; i <= n; i++) {
      k = ks[i]; split(k, p, "/")
      c = (p[1] == "sysfs") ? "kernel" : ((p[2] in cat) ? cat[p[2]] : "ui")
      print c "|" p[2] "|" last[k]
    }
  }' /data/adb/asb/apply_ledger 2>/dev/null)
LCLED

# kernel: compare each enabled control with what apply would write (read-only verify mode)
if [ "$PROFILE" != stock ] && [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
  while IFS='|' read -r _lck _lcs _lcm _lcl _lcb; do
    [ -n "$_lck" ] && [ "$_lcm" != stock ] || continue
    case "$_lcs" in
      holds|covered_by_timer_migration) _lc kernel ok ;;
      drift) _lc kernel bad "$(_s "$T_LC_DRIFT" "$_lck" "$_lcb" "$_lcl")" ;;
      not_exposed) _lc kernel nosup "$_lck" ;;
      not_readable|not_writable) _lc kernel bad "$(_s "$T_LC_REFUSED" "$_lck" "$_lcs")" ;;
    esac
  done <<LCKER
$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_kernel_controls.sh" verify 2>/dev/null)
LCKER
fi

# ── The matrix ─────────────────────────────────────────────────────────────────────
_lc_tok=0; _lc_tchk=0; _lc_rows=""; _lc_idle=""
for _lcc in iface feel net camera audio battery kernel zygisk ui; do
  eval "_lcn=\$_lc_n_$_lcc _lco=\$_lc_ok_$_lcc _lcs=\$_lc_ns_$_lcc _lcw=\$_lc_w_$_lcc _lcl_n=\$_lc_l_$_lcc _lcg=\$T_LC_G_$(printf '%s' "$_lcc" | tr 'a-z' 'A-Z')"
  if [ "$_lcn" -eq 0 ]; then _lc_idle="${_lc_idle}${_lc_idle:+, }$_lcg"; continue; fi
  _lcx=$((_lcn - _lcs - _lcw - _lcl_n)); _lc_tok=$((_lc_tok + _lco)); _lc_tchk=$((_lc_tchk + _lcx))
  if [ "$_lco" -lt "$_lcx" ]; then _lci="⚠️"; elif [ "$_lcw" -gt 0 ] || [ "$_lcl_n" -gt 0 ]; then _lci="⏳"; elif [ "$_lcx" -gt 0 ]; then _lci="✅"; else _lci="⚪"; fi
  _lcl="$_lcg  $_lco/$_lcx"
  [ "$_lcw" -gt 0 ] && _lcl="$(_join "$_lcl" "$(_s "$T_LC_WAIT_N" "$_lcw")")"
  [ "$_lcl_n" -gt 0 ] && _lcl="$(_join "$_lcl" "$(_s "$T_LC_LINK_N" "$_lcl_n")")"
  [ "$_lcs" -gt 0 ] && _lcl="$(_join "$_lcl" "$(_s "$T_LC_NOSUP_N" "$_lcs")")"
  _lc_rows="${_lc_rows}       $_lci  $_lcl
"
done
if [ -n "$_lc_rows" ]; then
  echo ""
  _f "  🔎  $T_LC_HEAD" "$_lc_tok" "$_lc_tchk"
  printf '%s' "$_lc_rows"
  [ -z "$_lc_nosup" ] || _f "       ⚪  $T_LC_NOSUP" "$_lc_nosup"
  [ -z "$_lc_idle" ] || _f "       ·  $T_LC_IDLE" "$_lc_idle"
fi

echo ""
if [ -n "$_bad" ]; then
  _f "  ⚠️  $T_BAD_HEAD"
  printf '%s\n' "$_bad"
else
  # A clean governor/app-op apply does not make a ROM-refused settings key applied.
  # Use each key's latest ledger result, exactly as asbdiag's REFUSED verdict does;
  # an earlier refusal corrected by a later write must not poison this summary.
  _act_ref_rows="$(awk -F'|' '$2 != "reconcile" {
      # buildfix27/28 retired optional vendor/private settings at their active writers.
      # Historical rows remain read-only evidence; an unmanaged key is not an outstanding
      # Action failure. Supported, actively managed keys still use latest-result reporting.
      if ($2 == "settings" && ($3 == "network_recommendations_enabled" ||
          $3 == "cloud_dns_happy_eyeballs_priority_enabled" ||
          $3 == "assisted_gps_enabled" || $3 ~ /^gps_xtra_server(_[12])?$/ ||
          $3 ~ /^ntp_server(_[234])?$/)) next
      k = $2 "/" $3; last[k] = $7
    }
    END {
      for (k in last) if (last[k] == "not_writable" || last[k] == "readback_mismatch") print k
    }' /data/adb/asb/apply_ledger 2>/dev/null | sort)"
  _act_ref_n="$(printf '%s\n' "$_act_ref_rows" | awk 'NF { n++ } END { print n+0 }')"
  if [ "$_act_ref_n" -gt 0 ]; then
    _act_ref_names="$(printf '%s\n' "$_act_ref_rows" | awk 'NF && n < 3 { s = s (s ? ", " : "") $0; n++ } END { print s }')"
    _f "  ⚠️  $T_ALL_REFUSED" "$_act_ref_n" "${_act_ref_names:-unknown}"
  else
    _f "  ✅  $T_ALL_OK"
  fi
fi

# The link, not the launch.
#
# This used to open Telegram every time the report finished. A diagnostic command should
# not take over the screen when someone is reading its output - and a person running it to
# investigate a problem is the least likely to want an app switch at that moment. The
# address is printed instead, and the WebUI already has a button for those who want it.
echo ""
echo "  ─────────────────────────────"
echo "  💬  t.me/KRILIKD"
echo ""

exit 0
