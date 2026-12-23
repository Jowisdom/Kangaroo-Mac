#include <stddef.h>
void *kh_parse(const char *bytes, size_t length);
void kh_free_document(void *document);
void *kh_root(void *document);
void *kh_child(void *node);
void *kh_next(void *node);
int kh_type(void *node);
const char *kh_name(void *node);
const char *kh_text(void *node);
void *kh_first_attribute(void *node);
void *kh_next_attribute(void *attribute);
const char *kh_attribute_name(void *attribute);
char *kh_attribute_value(void *document, void *attribute);
void kh_free_string(char *value);
