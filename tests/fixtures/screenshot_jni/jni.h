#pragma once
#include <cstdarg>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>
using jint = int32_t; using jlong = int64_t; using jboolean = uint8_t;
using jobject = void *; using jstring = void *; using jclass = void *;
using jintArray = void *; using jobjectArray = void *; using jfieldID = void *; using jmethodID = void *;
#define JNI_FALSE 0
struct JNINativeMethod { char *name; char *signature; void *fnPtr; };
// objects: [offset, offset+24) ranges holding flat_binder_object data. Like libbinder's
// validateReadData, any int/string access overlapping one is counted and fails.
struct FixtureParcel { std::vector<uint8_t> data; int pos = 0; std::vector<int> objects; };
inline bool touches_object(const FixtureParcel &p, int from, int to) {
  for (int o : p.objects) if (from < o + 24 && to > o) return true;
  return false;
}
struct JNIEnv {
  bool error = false; bool no_window = false; int reads = 0; int writes = 0; int object_touches = 0; std::string str;
  bool ExceptionCheck() { return error; }
  void ExceptionClear() { error = false; }
  jint CallIntMethod(jobject o, jmethodID id, ...) {
    auto *p = static_cast<FixtureParcel *>(o); auto k = reinterpret_cast<uintptr_t>(id);
    if (k == 1) return p->pos;
    if (k == 3) return static_cast<int>(p->data.size());
    if (k == 4) ++reads;
    if (k == 4 && touches_object(*p, p->pos, p->pos + 4)) { ++object_touches; p->pos += 4; return 0; }
    if (k == 4 && p->pos >= 0 && p->pos + 4 <= static_cast<int>(p->data.size())) {
      int32_t n; std::memcpy(&n,p->data.data()+p->pos,4); p->pos += 4; return n;
    }
    error = true; return 0;
  }
  void CallVoidMethod(jobject o, jmethodID id, ...) {
    auto *p = static_cast<FixtureParcel *>(o); auto k = reinterpret_cast<uintptr_t>(id);
    va_list args; va_start(args,id); int value=va_arg(args,int); va_end(args);
    if (k == 2 && value >= 0 && value <= static_cast<int>(p->data.size())) { p->pos=value; return; }
    if (k == 5) ++writes;
    if (k == 5 && touches_object(*p, p->pos, p->pos + 4)) { ++object_touches; error = true; return; }
    if (k == 5 && p->pos >= 0 && p->pos + 4 <= static_cast<int>(p->data.size())) {
      std::memcpy(p->data.data()+p->pos,&value,4); p->pos+=4; return;
    }
    error=true;
  }
  jobject CallObjectMethod(jobject o, jmethodID id, ...) {
    auto *p = static_cast<FixtureParcel *>(o);
    if (reinterpret_cast<uintptr_t>(id) != 6 || p->pos < 0 || p->pos+4 > static_cast<int>(p->data.size())) { error=true; return nullptr; }
    int32_t n; std::memcpy(&n,p->data.data()+p->pos,4);
    if (n>=0 && touches_object(*p, p->pos, p->pos + 4 + 2*(n+1))) { ++object_touches; error=true; return nullptr; }
    p->pos+=4;
    if (n<0 || n>100 || p->pos+2*(n+1)>static_cast<int>(p->data.size())) { error=true; return nullptr; }
    str.clear(); for (int i=0;i<n;++i) { str.push_back(char(p->data[p->pos])); p->pos+=2; }
    p->pos+=2; p->pos=(p->pos+3)&~3; return &str;
  }
  const char *GetStringUTFChars(jstring s, void *) { return static_cast<std::string *>(s)->c_str(); }
  void ReleaseStringUTFChars(jstring, const char *) {}
  void DeleteLocalRef(jobject) {}
  jclass FindClass(const char *name) {
    if (!std::strcmp(name,"android/os/Build$VERSION")) return reinterpret_cast<jclass>(11);
    if (!std::strcmp(name,"android/view/IWindowSession$Stub")) return reinterpret_cast<jclass>(12);
    if (!std::strcmp(name,"android/os/Parcel")) return reinterpret_cast<jclass>(13);
    error=true; return nullptr;
  }
  // full_table: IWindowSession$Stub as AOSP declares it (android15/16-qpr2-release and
  // android17-release IWindowSession.aidl). Codes 1001.. are arbitrary but distinct.
  bool full_table = false; std::vector<std::string> field_lookups;
  static const char *const *aosp_fields(jint level, int &n) {
    static const char *const s35[] = {"TRANSACTION_addToDisplay","TRANSACTION_addToDisplayAsUser",
      "TRANSACTION_addToDisplayWithoutInputChannel","TRANSACTION_relayout","TRANSACTION_relayoutAsync"};
    static const char *const s37[] = {"TRANSACTION_addToDisplay","TRANSACTION_addToDisplayAsUser",
      "TRANSACTION_relayout","TRANSACTION_relayout2","TRANSACTION_relayoutAsync","TRANSACTION_relayoutAsync2"};
    if (level == 37) { n = 6; return s37; }
    n = 5; return s35;
  }
  jfieldID GetStaticFieldID(jclass cls,const char *name,const char *) {
    if (full_table && cls==reinterpret_cast<jclass>(12)) {
      field_lookups.emplace_back(name);
      int n = 0; const char *const *names = aosp_fields(sdk, n);
      for (int i = 0; i < n; ++i) if (!std::strcmp(name, names[i])) return reinterpret_cast<jfieldID>(uintptr_t(100 + i));
      error = true; return nullptr;
    }
    if (cls==reinterpret_cast<jclass>(11) && !std::strcmp(name,"SDK_INT")) return reinterpret_cast<jfieldID>(20);
    if (!no_window && cls==reinterpret_cast<jclass>(12) && !std::strcmp(name,"TRANSACTION_addToDisplay")) return reinterpret_cast<jfieldID>(24);
    if (!no_window && cls==reinterpret_cast<jclass>(12) && !std::strcmp(name,"TRANSACTION_relayout")) return reinterpret_cast<jfieldID>(21);
    if (!no_window && sdk==37 && cls==reinterpret_cast<jclass>(12) && !std::strcmp(name,"TRANSACTION_relayout2")) return reinterpret_cast<jfieldID>(22);
    if (!no_window && sdk==37 && cls==reinterpret_cast<jclass>(12) && !std::strcmp(name,"TRANSACTION_relayoutAsync2")) return reinterpret_cast<jfieldID>(23);
    error=true; return nullptr;
  }
  jint sdk=37;
  jint GetStaticIntField(jclass,jfieldID id) {
    if (reinterpret_cast<uintptr_t>(id) >= 100) return jint(1001 + (reinterpret_cast<uintptr_t>(id) - 100));
    return id==reinterpret_cast<jfieldID>(20) ? sdk : id==reinterpret_cast<jfieldID>(22) ? 43 : id==reinterpret_cast<jfieldID>(23) ? 44 : id==reinterpret_cast<jfieldID>(24) ? 41 : 42; }
  jmethodID GetMethodID(jclass,const char *name,const char *) {
    const char *names[]={"dataPosition","setDataPosition","dataSize","readInt","writeInt","readString"};
    for (int i=0;i<6;++i) if (!std::strcmp(name,names[i])) return reinterpret_cast<jmethodID>(uintptr_t(i+1));
    error=true; return nullptr;
  }
};
