// SPDX-FileCopyrightText: 2026 Peter Bolin
// SPDX-License-Identifier: GPL-3.0-only
// Test-only GTK module. Report fixed markers for labels in the running editor,
// never the widget contents, which could include a path or document text.
#include <gtk/gtk.h>
#include <libintl.h>
#include <string.h>
#include <stdio.h>

static const struct { const char *label, *marker; } expected[] = {
    { "Gestisci sessioni…", "menu" },
    { "Scarta modifiche non salvate…", "discard" },
    { "1 scheda   ·", "one" },
    { "2 schede   ·", "two" },
    { "Ripristina cursore e selezione", "preferences" },
    { "Selezionare un file o una bozza", "preview" },
    { "Le modifiche non salvate selezionate andranno perse", "warning" },
    { "Manage Sessions…", "fallback" },
};

static void inspect (GtkWidget *widget, gpointer data) {
    static gboolean seen[G_N_ELEMENTS (expected)];
    if (GTK_IS_LABEL (widget)) {
        const char *label = gtk_label_get_text (GTK_LABEL (widget));
        for (guint i = 0; i < G_N_ELEMENTS (expected); ++i) {
            if (g_str_equal (expected[i].marker, "preview") && !gtk_widget_get_mapped (widget)) continue;
            if (!seen[i] && strstr (label, expected[i].label)) {
                seen[i] = TRUE;
                g_print ("translation-probe %s\n", expected[i].marker);
                fflush (stdout);
            }
        }
    }
    if (GTK_IS_MENU_ITEM (widget)) {
        GtkWidget *menu = gtk_menu_item_get_submenu (GTK_MENU_ITEM (widget));
        if (menu) inspect (menu, NULL);
    }
    if (GTK_IS_CONTAINER (widget))
        gtk_container_foreach (GTK_CONTAINER (widget), inspect, NULL);
}

static gboolean poll_labels (gpointer data) {
    GList *windows = gtk_window_list_toplevels ();
    for (GList *item = windows; item; item = item->next)
        if (gtk_widget_get_mapped (item->data))
            inspect (item->data, NULL);
    g_list_free (windows);
    // A plugin that changed the global domain would break Xed's own lookups.
    g_assert_cmpstr (textdomain (NULL), ==, "xed");
    g_assert_cmpstr (gettext ("_Edit"), ==, dgettext ("xed", "_Edit"));
    if (g_strcmp0 (g_getenv ("LANGUAGE"), "it") == 0)
        g_assert_cmpstr (gettext ("_Edit"), !=, "_Edit");
    return G_SOURCE_CONTINUE;
}

G_MODULE_EXPORT void gtk_module_init (gint *argc, gchar ***argv) {
    g_timeout_add (100, poll_labels, NULL);
}
