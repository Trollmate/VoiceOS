// The project references both WPF and WinForms: WPF for all UI, WinForms purely
// for NotifyIcon (the tray) and Screen/Cursor. Their implicit usings collide on
// a dozen common type names, so the WPF meaning is pinned globally here.
// Code that genuinely wants the WinForms type qualifies it in full.

global using Application = System.Windows.Application;
global using Brush = System.Windows.Media.Brush;
global using Button = System.Windows.Controls.Button;
global using Brushes = System.Windows.Media.Brushes;
global using Clipboard = System.Windows.Clipboard;
global using Color = System.Windows.Media.Color;
global using Colors = System.Windows.Media.Colors;
global using Control = System.Windows.Controls.Control;
global using DataFormats = System.Windows.DataFormats;
global using DragEventArgs = System.Windows.DragEventArgs;
global using MessageBox = System.Windows.MessageBox;
global using OpenFileDialog = Microsoft.Win32.OpenFileDialog;
global using SaveFileDialog = Microsoft.Win32.SaveFileDialog;
global using Point = System.Windows.Point;
global using Size = System.Windows.Size;
global using UserControl = System.Windows.Controls.UserControl;
