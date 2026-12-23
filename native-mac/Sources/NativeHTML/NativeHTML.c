#include "NativeHTML.h"
#include <libxml/HTMLparser.h>
#include <libxml/tree.h>
#include <limits.h>
void *kh_parse(const char *bytes, size_t length) {
    if (!bytes || length > INT_MAX) return NULL;
    return htmlReadMemory(bytes, (int)length, NULL, "UTF-8",
        HTML_PARSE_RECOVER | HTML_PARSE_NONET | HTML_PARSE_NOERROR | HTML_PARSE_NOWARNING | HTML_PARSE_COMPACT);
}
void kh_free_document(void *document) { xmlFreeDoc(document); }
void *kh_root(void *document) { return xmlDocGetRootElement(document); }
void *kh_child(void *node) { return ((xmlNodePtr)node)->children; }
void *kh_next(void *node) { return ((xmlNodePtr)node)->next; }
int kh_type(void *node) { return ((xmlNodePtr)node)->type; }
const char *kh_name(void *node) { return (const char *)((xmlNodePtr)node)->name; }
const char *kh_text(void *node) { return (const char *)((xmlNodePtr)node)->content; }
void *kh_first_attribute(void *node) { return ((xmlNodePtr)node)->properties; }
void *kh_next_attribute(void *attribute) { return ((xmlAttrPtr)attribute)->next; }
const char *kh_attribute_name(void *attribute) { return (const char *)((xmlAttrPtr)attribute)->name; }
char *kh_attribute_value(void *document, void *attribute) { return (char *)xmlNodeListGetString(document, ((xmlAttrPtr)attribute)->children, 1); }
void kh_free_string(char *value) { xmlFree(value); }
