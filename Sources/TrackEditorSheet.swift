import SwiftUI
import PhotosUI

struct PhotoPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: PhotoPicker

        init(_ parent: PhotoPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.dismiss()
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else { return }

            provider.loadObject(ofClass: UIImage.self) { object, _ in
                if let uiImage = object as? UIImage {
                    DispatchQueue.main.async {
                        self.parent.image = uiImage
                    }
                }
            }
        }
    }
}

struct TrackEditorSheet: View {
    let track: Track
    let initialCover: UIImage?
    let collections: [String]
    let onSave: (_ title: String, _ collection: String, _ newCover: UIImage?, _ removeCover: Bool) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var selectedCollection: String
    @State private var newCollectionName: String = ""
    @State private var pickedImage: UIImage?
    @State private var removeCover: Bool = false
    @State private var showPhotoPicker = false
    @State private var showDeleteConfirm = false

    init(
        track: Track,
        initialCover: UIImage?,
        collections: [String],
        onSave: @escaping (String, String, UIImage?, Bool) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.track = track
        self.initialCover = initialCover
        self.collections = collections
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: track.title)
        _selectedCollection = State(initialValue: track.collectionName)
    }

    private var previewImage: UIImage? {
        if removeCover { return nil }
        return pickedImage ?? initialCover
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Обложка")) {
                    HStack {
                        Spacer()
                        VStack(spacing: 12) {
                            Group {
                                if let img = previewImage {
                                    Image(uiImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    ZStack {
                                        Color(white: 0.85)
                                        Image(systemName: "photo")
                                            .font(.system(size: 36))
                                            .foregroundColor(.gray)
                                    }
                                }
                            }
                            .frame(width: 170, height: 170)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .onTapGesture {
                                showPhotoPicker = true
                            }

                            HStack(spacing: 18) {
                                Button("Выбрать фото") {
                                    showPhotoPicker = true
                                }
                                if previewImage != nil {
                                    Button("Убрать", role: .destructive) {
                                        pickedImage = nil
                                        removeCover = true
                                    }
                                }
                            }
                            .font(.subheadline)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }

                Section(header: Text("Название трека")) {
                    TextField("Название", text: $title)
                }

                Section(header: Text("Коллекция")) {
                    Picker("Выбрать", selection: $selectedCollection) {
                        ForEach(collections, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    TextField("Или создать новую коллекцию...", text: $newCollectionName)
                }

                Section {
                    Button("Удалить трек", role: .destructive) {
                        showDeleteConfirm = true
                    }
                }
            }
            .navigationTitle("Настройка трека")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        let trimmedNew = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let finalCollection = trimmedNew.isEmpty ? selectedCollection : trimmedNew
                        onSave(title, finalCollection, pickedImage, removeCover)
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPicker(image: $pickedImage)
            }
            .onChange(of: pickedImage) { newImg in
                if newImg != nil {
                    removeCover = false
                }
            }
            .alert("Удалить трек?", isPresented: $showDeleteConfirm) {
                Button("Удалить", role: .destructive) {
                    onDelete()
                    dismiss()
                }
                Button("Отмена", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
    }
}
