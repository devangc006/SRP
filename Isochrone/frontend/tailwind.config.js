/** @type {import('tailwindcss').Config} */
export default {
  content: ["./index.html", "./src/**/*.{js,jsx}"],
  theme: {
    extend: {
      colors: {
        tactical: {
          bg: "#0B0F14",
          surface: "#111827",
          panel: "#151D2B",
          border: "#1F2937",
        },
      },
    },
  },
  plugins: [],
};
